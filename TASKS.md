# Re:Dollars iOS — 开发进度

> 本文件是**唯一的进度事实源**。任务状态随开发实时更新，规则见 `CLAUDE.md`。
> 蓝图见 `IOS_APP_SPEC.md`，接口实测结论见 `VERIFICATION.md`。

**状态图例**：`[ ]` 未开始 · `[~]` 进行中 · `[x]` 已完成 · `[!]` 阻塞 · `[-]` 已放弃/不做

**最后更新**：2026-07-23 · **当前阶段**：**Phase 2 进行中** —— rymk-auth 授权 + Bearer 已通；

> 🛠 **2026-07-23 滚动大手术（分支 feat/chat-scroll-rework）**：消息行渲染整体改为
> **UIKit 精确布局**（UIKit 例外③，用户拍板，方案见 `CHAT_UIKIT_PLAN.md`）。
> 起因：SwiftUI 内容塞 UITableView 的行高「自测高→滚动中乱跳 / 离屏测量钉死→截断 /
> 冻结→间距忽大忽小」三难无解（模拟器抓 log 逐一实证，史料见 `SCROLL_HANDOFF.md`）。
> 照 refs/telegram-ios asyncLayout 两段式：`MessageLayoutEngine` 纯函数产出全部 frame+总高，
> `ChatMessageCell` 按 frame 摆放，TextKit 测高与渲染同配置。模拟器实测**刚体判据全绿**
>（慢拖 123 帧 contentSize 恒定、636 帧压力 0 收缩、无截断/重叠）。已装真机待用户验手感。
> 图片尺寸：后端 image_meta 实测全 null → 占位一次重排（停手后定点做），会话内之后刚体。
> **同日续（UI 打磨批，用户真机反馈驱动，均模拟器截图验证 + 已装真机）**：
> ① 回复/编辑条浮动玻璃底（并按用户要求去掉左侧蓝竖条）；② 弃系统 .link 属性改自定义
> .chatLink（TextKit 强制默认蓝在己方蓝气泡上犯冲，颜色回归可控：己方白/他方 tint）；
> ③ 图片占位→真尺寸重排加视觉缓冲（图片淡入 0.22s + 行高 0.25s 动画）；
> ④ **发表情**（对照 Android Composer）：统一 `SmileyPicker` —— `.reactions` 仅 bgm 码
> （Bangumi 反应不收大表情）、`.composer` 加 Musume/Blake 分节；ReactionPickerSheet 改薄封装
> （旧 iOS11 风蓝字 tab 一并现代化）；语音挪进「+」菜单；⑤ 输入框改**双键**：表情靠左 +
> 发送靠右（无内容灰色禁用，不再单键变身）；⑥ 打字指示挪进标题胶囊（默认 Dollars，
> 有人打字换「XX 正在输入…」，模拟器实测联动）；⑦ 面板与键盘互斥 + **列表拖动即收面板**
> （倒置表触摸方向语义相反：实测手指向下 = distance 增大，故双向阈值 8pt 判定）；
> ⑧ 修表情 tab 玻璃背景吞点击（多 glassEffect 无容器拦截手势 → 改 ultraThinMaterial 纯填充）。
BBCode 解析/渲染 + 图片查看器（GIF/看大图/保存）已上真机；已修发帖导航竞态、补 WebView host 白名单；
回底/乱跳彻底重做为**倒置 UITableView**（参考 refs/exyte-chat，UIKit 例外②，真机初步确认 OK）。
Phase 2 富媒体一批（BMO 表情、图片墙+分页、上传含图片/相册视频/文件/语音、渲染缓存）+
撤回/编辑消息、回复引用预览，**均已实现并真机验证通过**。视频因媒体主机 Cloudflare 托管质询，
改用 WKWebView 全屏播放（例外①扩展）；媒体请求统一带浏览器 UA。
WS 出站事件已**全量对照后端**：撤回/编辑处理，reaction/已读/在线名单/通知明确记为 Phase 3。
> ✅ **2026-07-22 第二轮：以上均经用户真机验证通过**（相对上一提交 f7763da）。
> ✅ **2026-07-22 第三轮**：图片长按菜单改系统 `confirmationDialog`（iOS 26 操作表样式）；
> 修复 BBCode 斜体对中文无效 —— 根因是中文字体无 italic 变体，改用 shear 几何倾斜（`c=-0.25`），
> 含斜体时走 FlowLayout 流式路径逐 token 渲染，斜体/非斜体混排且各自独立变换。
下一步：补「主动撤回/编辑自己消息」入口 + Phase 3 社交（reaction、已读、通知）。
> 🛠 **2026-07-22 第四轮（接手半成品 Phase 3）**：回复（长按+左滑）、编辑/撤回自己消息、搜索挪进三点菜单、
> 打字状态收发（修 typing 字段名 + 补 join「授权」握手）、长按菜单从独立 UIWindow 改为应用内覆盖层
> （治「发灰+点不动」）、去掉转发、修 reaction 空昵称 400。**编译通过 + 55 测试全过**。
> 🛠 **2026-07-22 第五轮（真机反馈修正）**：① 左滑回复**方向反了** → 改用 `.global` 坐标系判向
> （倒置表把 `.local` 平移符号翻转了）；② **快捷贴表情内嵌** bundle（`Resources/QuickEmoji/*.gif`，
> 弱网不再卡）；③ **性能**：`refreshOwnProfileFromMessages` 拿到本人昵称后不再每次重建都全表扫；
> ④ 补动画：打字指示器进出 / 反应芯片增删 / 回复条进出。**已装真机。**
> 🛠 **2026-07-22 第六轮（真机反馈修正）**：① 快捷贴表情**点了没反应** → 根因内嵌 `AnimatedImageView`
> （UIImageView）吞点击，`EmojiIcon` 整体 `allowsHitTesting(false)` 让点击穿透回 Button；
> ② **全局缺按下反馈** → `PressableButtonStyle`/`MenuRowButtonStyle`（按下缩放+变淡/整行高亮），
> 套到长按菜单行、反应芯片、快捷表情、回底/提及钮、发送钮；③ 左滑回复箭头对**己方右对齐消息被裁**
> → 图标改钉在整行右缘固定位；④ 左滑回复**方向反了**（第五轮改了 SwiftUI 版仍不稳）→ 见下条彻底重做。
> 🛠 **2026-07-22 第七轮（滚动不跟手 + 搜索跳转）**：
> ⑧ **「进 Phase3 后上下滑不跟手」根因** = 每个 cell 挂了一个 SwiftUI `DragGesture`（左滑回复），
>    与列表 pan 竞争仲裁 → 起手一顿。先撤掉 per-cell SwiftUI 手势（上下滑立刻恢复跟手）。
>    左滑回复几经折腾（自绘 pan + 冻结滚动 + 低阈值识别器）仍卡/有延迟 —— **最终照 refs/exyte-chat
>    UIList 用 `UITableView` 原生 `leadingSwipeActionsConfigurationForRowAt`**（UIKit 驱动，顺滑不卡）：
>    倒置表旋 180° 故物理左滑对应 UIKit `leading` 边、图标预旋转 180° 保持正立、
>    `performsFirstActionWithFullSwipe` 快速左滑到底即回复。**别再回退到自绘 pan**（试过，都卡）。
> ⑨ **搜索结果点击不跳** = 目标常不在已加载窗口，`scrollToRow` 找不到。新增 `ChatStore.loadContextIfNeeded`
>    （`GET /messages/context/{id}` 合并）→ `ChatScreen.jump(to:)` 先拉上下文再滚。搜索/通知/回复引用共用。
> 🛠 **2026-07-22 第八轮（Liquid Glass 透视 —— Telegram 式悬浮输入栏）**：先查成熟实现：
>    exyte 是 `VStack{list; input}` 叠放（非透视）；**Telegram 才是「列表铺满全屏 + 底部 inset =
>    输入栏+键盘 + 半透明面板浮于其上」**，据此重做（红底测试已确认内容延伸到输入栏后方、透过玻璃可见）：
>    ① `ChatScreen` 输入栏从 `safeAreaInset` 改为 `ZStack` 内悬浮，列表 `.ignoresSafeArea(.all,.bottom)`
>       铺满全屏，输入栏不忽略键盘 → 随键盘上浮；量列表底缘与输入栏顶端之差得 `bottomInset`。
>    ② `InvertedMessageList` 加 `bottomInset` → `contentInset.top`（旋转后即视觉底部）；
>       **贴底/回底基准从 `0` 改为 `-adjustedContentInset.top`**（对照 exyte `minOffset`），
>       apply/updateUIView/scrollViewDidScroll 全部改用 `restingOffsetY`；输入栏长高/键盘升降时
>       更新 inset 并把贴底态同步顶到新基准。回底/提及钮抬到输入栏之上（padding += bottomInset）。
> 🛠 **2026-07-22 第九轮（玻璃透视三个真机回归）**：靠真机黄框读数（`inset=50 listB=898 compT=848`）定位：
>    ① 冷启动最新消息钻到底 + 回底钮重叠 = `bottomInset` 少算 34pt（Home 指示条）——`.frame(in:.global).maxY`
>       只到安全区下边界，倒置表实际画到真屏幕底。**补 `+ safeAreaInsets.bottom`** 得真底，另 +8pt 留缝。
>    ② 「果冻屏」= 自适应行高的估算(60)与真高对不上 + **图片加载后 cell 重排**（`MessageImage` 占位
>       200×150 → 加载后真比例，每次滚进视野重排一次）。加 `heightCache`（`estimatedHeightForRowAt`
>       返回实测高）+ **`ImageNaturalSizeCache`**（会话级记住原图尺寸，cell 一创建就用正确尺寸、不再重排）。
>       另去掉贴底时每帧 `messages.map.max()` 的 O(n) 扫描（改 `messages.last`）。
> ⏳ **待真机确认**：果冻屏是否消（首次滚过含图消息可能仍settle一次，之后应顺）；键盘升降联动；键盘收起时机。
> ⛔ **2026-07-23 滚动卡顿/行高抖动/气泡截断未解，转交新会话** —— 见根目录 **`SCROLL_HANDOFF.md`**。
>    做了玻璃悬浮输入栏后出现：向下滚卡顿、向上翻历史行高变+气泡截断风险。已试并放弃：精确测高（重叠）、
>    `estimatedRowHeight=0`（重叠）/`=60`（抖）、`willDisplay` 记高度缓存（截断）。当前是「不重叠但仍卡」的可用基线
>    （版本号跳过 O(n) + 滚动中推迟 apply + image_meta 预热图片尺寸）。方向建议：对照 `refs/exyte-chat` UIList 的
>    **reloadData + 精确偏移保存 + CATransaction**（我们用 diffable + 锚定 delta 可能不够精确），及 `refs/telegram-ios` 的精确布局。
> 🛠 **2026-07-23 第十轮（接手滚动卡顿，按交接方向修）**：三处修复，编译通过、**已装真机待手感确认**：
>    ① **image_meta 缓存键错位（已验证的根因）**：后端生成键时剥了 query（`messageService` 里 `url.split('?')[0]`），
>       iOS 却用 BBCode 里的完整 URL 查 → 带 query 的图永远 miss → 占位 200×150 → 解码后重排 → 行高抖/截断风险。
>       `ImageNaturalSizeCache` 键统一剥 query（populate / 查询 / record 同一口径）。
>    ② **apply() 包禁动画事务**（补 exyte parity）：`CATransaction.setDisableActions(true)` + `UIView.performWithoutAnimation`
>       裹住「换数据 + layoutIfNeeded + 还原偏移」整段 —— 自适应行高校正与偏移还原不再被隐式动画插帧。
>    ③ 本地发图上传时用已知像素尺寸预热缓存（自己发的图 WS 首播无 image_meta 也行高一出生就正确）。
> ⏳ **待真机确认**：向下滚卡顿、翻历史行高变/截断是否消。若仍卡，下一步是 Telegram 式精确行高（交接 §6.3）。
> 🛠 **2026-07-23 第十一轮（根因锁定：自适应估算校正 → 钉死行高）**：真机反馈「滚动中气泡乱跳、间距变化」
>    未解 → 根因不是数据更新路径，而是 `estimatedRowHeight=automaticDimension` 的**滚动平均估值**对混合内容
>    （44pt 文字 ↔ 300pt 图片）永远估不准，**每行进视口都触发一次高度校正、推动可见行**。用户授权 UIKit 特例③。
>    对照 refs/telegram-ios（全量精确布局 + 同步事务）做平价替代——内容仍 SwiftUI 渲染，只把行高钉死：
>    ① `heightForRowAt` = 离屏 `UIHostingController` 按真实表宽量精确高（复用单 controller、`.id(item)` 隔离 @State、
>       traitOverrides 对齐深浅色/动态字体）+ 缓存；校正只发生在视口外边缘，可见行永不被推动。
>    ② `estimatedHeightForRowAt` = 已测量的精确值 / 按类型粗估（只管离屏 contentSize 预排）。
>    ③ 上次精确测高失败（量偏小→重叠）的根因是**异步图片**；现有 image_meta/上传预热覆盖，漏网的由
>       `.imageNaturalSizeDidChange` 通知 → 定位引用行 → 作废钉高 → begin/endUpdates 重查 + 锚定还原（滚动中攒着）。
>    ④ reconfigure 后 begin/endUpdates 强制可见行重查高；动态字体变化全量重量；跳转消息加二段无声校正
>       （首跳走粗估几何可能偏）。**编译通过、已装真机，待手感确认。**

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
      - [x] 下滑收键盘（2026-07-20）：输入栏挂在 `safeAreaInset` 上、不在 `ScrollView` 内，
            `scrollDismissesKeyboard` 的默认值 `.automatic` 关联不到这个滚动区，
            键盘一直不收。必须**显式**写 `.scrollDismissesKeyboard(.interactively)`。
            → 约束：凡是「输入控件在 safeAreaInset / overlay 里」的屏，都要显式声明该修饰符。
      - [x] 输入栏抽成独立 `ChatComposer`（2026-07-20）—— 修掉两个同源 bug：
            「打字打一半发送键跳回语音」+「收起键盘输入的文字消失」。
            **根因**：`actionSlot` 用 `if hasDraft { Button } else { Image }`，
            HStack 第二个子节点在两种类型间跳变 → SwiftUI 重新识别兄弟节点 →
            紧邻的 `TextField(axis: .vertical)` 被重建 → 输入法未上屏的文字丢失
            → 丢字又让 `hasDraft` 翻回 false，图标跳回语音，自我强化。
            ⚠️ 旧注释声称固定 `.frame` 已避开此问题 —— **错的**，
            固定 frame 只稳尺寸，稳不住结构标识。
            **解法**：① 输入栏改独立 View struct，不再是 ChatScreen 计算属性
            （消息列表刷新不再连带重建输入栏）；② 永远同一个 Button，只换里面的
            Image，样式差异走 `AnyShapeStyle` palette 而非 if 分支。
      - [x] **`ChatInputTextView`（UIKit 桥接，第 2 个被批准的例外）**（2026-07-20）：
            SwiftUI 的 `TextField`/`TextEditor` **不把输入法未提交的 marked text 写进绑定**，
            中文拼音组字期间 `text` 恒为空 → 发送键不出现 / 打到一半跳回语音。
            实测确认：输入框肉眼有「多多少少」，`text.count` 显示 0。
            SwiftUI 层无解，照 Telegram `ChatInputTextView` 的做法包 `UITextView`。
            ⚠️ **读写不对称，改这个文件前必读**：
            读（`textViewDidChange`→绑定）**不判** `markedTextRange`，组字文本也要同步，
            否则退化回原 bug；写（绑定→`UITextView`）**必须判** `markedTextRange == nil`，
            组字期间回写会打断输入法。
            ⚠️ 高度**必须走 `sizeThatFits(_:uiView:context:)`**，不要改回「手动回传高度」：
            手动方案只在文字变化时用当时的 `bounds.width` 量，首次布局宽度≈0 →
            一行字被算成多行、高度顶满上限，之后宽度就位却无重算时机，错误高度卡死
            （实测：胶囊撑到 5 行高、里面只有一行字）。`sizeThatFits` 由 SwiftUI
            带确定宽度来问，宽度变化自动重问，也不必异步写 state。
            `isScrollEnabled` 常开，靠 `sizeThatFits` 钳高度，不要按内容开关它。
            ⚠️ 输入胶囊的形状**不能用 `.capsule`**：胶囊圆角恒为高度一半，
            多行时（高 ~120）半径变成 60，左上角弧线把填充区推向右侧，文字落到填充区外。
            改用 `.rect(cornerRadius: 18, style: .continuous)` —— 单行 36 高配 18 半径，
            外观与胶囊一致，多行时圆角不再膨胀。
- [x] **翻阅历史时的新消息跳转**（2026-07-20，逻辑对照 `refs/preact`）：
      - 贴底判定：`ScrollBottomTracker.swift`，底部哨兵 + `GeometryReader`/`PreferenceKey`
        上报「距底距离」，阈值 50pt（对齐 preact 的 `scrollHeight-scrollTop-clientHeight<50`）。
        ⚠️ **不能用哨兵的 `onAppear`/`onDisappear` 写 state** —— 那是在布局过程中写，
        交互式收键盘时安全区逐帧变化会反复触发 body 重算，把 `UITextView` 打散、
        输入的文字消失（已踩过，见上）。preference 是 SwiftUI 为此提供的正规通道。
        默认值取 `.infinity`：哨兵未参与布局时一律当作「不在底部」，宁可少滚。
      - 未读/提及累计在 `ChatStore`：`unreadWhileScrolled`、`mentionJumpList`，
        `isAtBottom` 的 `didSet` 一回底就清零。提及靠**本地扫正文** `[user=<uid>]` 判定
        （BBCode 形态见 preact `utils/mentions.ts`），不依赖通知接口 —— iOS 侧尚未接通知。
      - 右下角两枚原生 SwiftUI 圆钮：`at`（提及，带队列计数）/ `chevron.down`（回底，带未读数）。
      - **编辑不打扰、发送才归位**：回到最新只挂在 `sendCount` 这个「发送完成」边沿上，
        不挂输入框内容变化 —— 翻历史时打字、输入框长高都不该把人拽回底部。
      - ⚠️ 底部锚点必须放在 `LazyVStack` **外面**（外层非惰性 `VStack`）：
        放里面时翻到上方它不会被实例化，`proxy.scrollTo` 找不到目标静默失败
        （实测：按钮出现但点击无反应）。锚点 id 固定，不要改回滚 `items.last`。
- [~] **回底/乱跳彻底重做 → 倒置 UITableView**（2026-07-21，参考 refs/exyte-chat，已装真机待确认）：
      修用户报的四点——「显隐闪烁」「跳转卡/不跟手」「点了回不到最新（翻得越深越不行）」
      「手动上翻消息乱跳」。
      **根因（架构级）**：纯 SwiftUI `ScrollView`/`LazyVStack` 干聊天有固有短板：`scrollTo` 靠估算
      未实例化行高一步跳，深翻必然滚不到底；顶插历史 / 底来新消息会推动当前视口 → 乱跳。
      渲染窗口 + 距离哨兵 + 反馈闭环那套是在跟 SwiftUI 死磕，治标不治本。
      **对策**：换 **倒置 `UITableView`**（`Features/Chat/InvertedMessageList.swift`，UIKit 例外②，
      已记入 CLAUDE.md）。整表 `transform=rotate(π)`、每行 `rotationEffect(180°)` 转正，最新消息恒在
      `contentOffset.y==0`：
      ① 回底 = `setContentOffset(y:0)`，硬边界必达，不再估算。**卡/不跟手/回不到** 一并消失。
      ② 新消息插 row0（内容顶端）、翻页插高 index（内容底端），都在视口外 → **乱跳消失**；
         非贴底时再用「锚定顶端可见行、更新后按同一相对位置还原偏移」双保险。
      ③ 贴底判定 = `contentOffset.y<=20`（对照 exyte `<=0`）；按钮显隐仍双阈值迟滞 120/60pt。
      - 删除：`stickToBottom`/`beginJumpToLatest`/`updateScrollDistance`/`logGeometry` 等整套，
        `ScrollBottomTracker.swift` 整文件，`ChatScreen` 的渲染窗口切片与反馈循环。
        新增 `ChatStore.updateScrollOffset(_:)`（贴底 + 按钮显隐两态收敛）。
      - refs 里新增 `refs/exyte-chat`（业界最成熟 SwiftUI 聊天库，其 `UIList` 即此法）。
      - ⚠️ 待真机确认项：贴底来新消息的自动跟随是否顺、深翻回底是否秒到、上翻是否稳、
        提及跳转（`scrollToRow(.middle)`）是否命中、键盘交互收起是否正常、内容是否被浮动输入栏遮挡。
- [~] **滚动卡顿**（2026-07-20 首报 → 2026-07-21 做了一轮确定性修复，待真机复评）：
      已修的是**确定的重复工作**（非猜测滚动机制）：
      ① 富文本解析缓存 `BBCodeCache`（同串记忆化）+ `MessageBubble` 一次取用 ——
         此前 blocks/isMediaOnly/bubble 各解析一遍，**每次 body 重算解析 3 遍**。
      ② `VideoBlock` 的 `AVPlayer` 改 `@State` 懒建 —— 此前每次 body 都新建播放器。
      ③ `AnimatedImageView.updateUIView` 同图不重设 —— 免得滚动每帧打断重启 GIF。
      → **仍待真机复评**：若还卡，再上 Instruments（Animation Hitches / Time Profiler）
        定位残余来源（候选：外层 `GeometryReader`+preference 每帧重算、按钮 glass 合成、
        含表情消息的 `FlowLayout` 子视图数）。不凭猜改滚动机制本身。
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

- [x] `Auth/RymkAuth.swift`：start URL 构造、nonce 校验、JWT 存 Keychain
      **端到端验证通过**（2026-07-20，模拟器读 os_log 逐步核验）：
      ① 发起 → ② shim 装载于 auth.ry.mk → ② opener.postMessage 被调用(724B)
      → ③ state 与 nonce 一致 → ④ Keychain 回读成功、JWT 合法且未过期
      → ⑤ 导航回 bgm.tv → 发帖 HTTP 200 `{"status":"ok"}`
      ⚠️ 载荷只解出 `exp`，`sub`/`uid`/`client`/`iss` 均不在其中 ——
      **尚未从 JWT 本身确认它绑定哪个用户**，待接 Bearer 后由后端回执确认。
- [x] `WebBridge` 注入 `window.opener` shim 接 postMessage —— `AuthBridge.swift`
      ⚠️ 必须 `atDocumentStart`：回调页用 `window.opener && ...` 保护那次 postMessage，
      晚一步注入判空就短路，JWT 被静默丢弃。
      ⚠️ 用 `defineProperty` 的 getter 而非裸赋值 —— 页面可能先跑 `window.opener = null`。
- [x] 流程结束后导航回 bgm.tv —— `RymkAuthSheet` 在 `handle` 成功后 `load("/dollars")`
- [x] 在途保护（同 uid 重复触发时忽略）—— `pendingNonce != nil` 即拒绝重复发起
      实测有效：授权链中途确实又经过 bgm.tv（日志可见二次装载 shim），nonce 未被重 mint
- [x] **`ensureOnBangumiOrigin()` 导航在途竞态**（2026-07-21 修复，待真机复现验证）：
      原缺陷：靠 `currentURL?.host` 早退，而 `currentURL` 只在 `didFinish` 赋值 ——
      导航在途期间它仍是上一页的值，于是页面尚未落地就放行发帖，`fetch` 被打断 → `-1`。
      **改法**：改成**等落定再判**的循环 —— `isLoading` 时先 `waitForNavigation()`，
      落定后仍不在 bgm.tv 才主动 `load("/dollars")`，上限 5 轮防异常重定向死循环。
      并让 `didFail` / `didFailProvisionalNavigation` 也回调 `onNavigationFinished`，
      否则加载失败时 waiter 永久挂起。
      → 待验证：真机上「授权后端 → 立刻发帖」不再 `-1`。
- [x] `Auth/KeychainStore.swift`：JWT 持久化。
      `kSecAttrAccessibleAfterFirstUnlock`（锁屏下也要可读，推送注册会用）
- [ ] **待验证**：真机走通「授权后端」菜单 → OAuth → JWT 入库 → 导航回 bgm.tv 后发帖仍正常
- [x] 把 JWT 接到后端请求的 `Authorization: Bearer`（2026-07-20）：
      `RestClient.setAuthToken` + `authorized(_:)`；`request()` 从 `data(from:)` 改走
      `URLRequest` 才挂得上 header。`ChatStore.applyAuthToken` 设置后即用 `auth/me` 自检。
      **模拟器实测：`[store] 后端鉴权校验：通过`**（后端接受该 token）。
      顺带修 `ChatStore` 曾建两个 `RestClient` 实例、token 只设其一的 bug。

#### 发现的既有缺口（非本次引入）

- [x] iOS 侧 WebView **导航 host 白名单**（2026-07-21）：补了 `decidePolicyFor`，
      对齐安卓 `ALLOWED_NAV_HOSTS`（bgm.tv / bangumi.tv / chii.in / auth.ry.mk，含子域）。
      外域主框架/新窗口 http(s) 交系统浏览器、其他 scheme 丢弃；**子框架 iframe 放行**
      （否则登录/OAuth 页里的第三方 iframe 会被踢去 Safari 弄坏流程）。
      → 待验证：真机上登录/授权流仍正常、消息里外链点开走 Safari。



- [x] BBCode 解析层（纯函数 + golden test）（2026-07-21）
      产出**节点树**（`BBBlock`/`BBInline`）而非 HTML —— 媒体交给 SwiftUI 原生渲染。
      语义对照 preact `bbcode.ts`：code 受保护不解析、引用内媒体降级成占位文字、
      `[mask][img]` 遮罩图特例、连续图片成网格、样式就近配对（非括号平衡）。
      实现用递归扫描而非多趟正则（`BBCodeParser` + `Smilies` 表情码表）。
      28 个 golden test 全通过（总数 55→84）。
      ⚠️ 暂缺：`(bmoXXX)` 先当普通文字（BMO 是后续独立任务）。
- [~] 行内渲染：样式、链接、`[user]` 提及、smilies（2026-07-21）
      `InlineText`：纯文字消息走单个 `Text`（保留整段选择）；**含表情**的消息改走
      逐行 `FlowLayout`（文字切 token + 表情是独立动图视图，CJK 逐字换行）。
      链接/提及用 `Text(AttributedString)` 带 `.link` 可点。
      **真机实测（截图确认）：bgm 表情内联、`[user]` 提及蓝字均正常。**
      ⚠️ 链接/样式/剧透尚未在真实消息上逐一目测（解析层有单测覆盖）。
- [~] 块级渲染：`[img]`、`[video]`、`[audio]`、`[code]`、`[quote]`（2026-07-21）
      `MessageContent`：图片走 `RemoteImage`/`AnimatedImageView`（`ImageLoader` actor
      缓存 + ImageIO 动图，不用 AsyncImage）；视频 AVKit `VideoPlayer`（`@State` 懒建）；
      音频紧凑播放行；代码等宽横滚块；引用左竖条 + 递归。**纯媒体消息不套气泡**。
      图片按真实比例缩放（`RemoteImage` 无固有尺寸，必须显式定 frame），多图统一方块网格。
      **真机实测：单图/多图比例正常、无气泡底。**
      ⚠️ video/audio/file/code/quote 已编译，尚未在真实消息上目测。
      ⚠️ 引用块跳转暂缺（需列表 ScrollViewProxy，与提及跳转同一基础设施）。
- [~] `[mask]` 剧透条（2026-07-21）
      文字遮罩：MVP 用等宽块字符遮盖，点整条消息揭开（`SpoilerReveal`）。
      遮罩图：`MessageImage` 用 `.ultraThinMaterial` 盖住，点一下揭开。
      ⚠️ 文字遮罩「黑条点开」的精细版、以及与遮罩内链接的点击竞争，待后续。
- [x] GIF / 动图支持（2026-07-21）：`ImageLoader` 用 ImageIO 解多帧，合成动画 `UIImage`；
      `AnimatedImageView`（UIImageView 包装）播放。块级图片与行内表情统一走这条路径。
      行内表情因此改为**流式布局** `FlowLayout`（表情是真视图，可动、可定尺寸）——
      纯文字消息仍走单 `Text`（保留整段选择），仅含表情时用流式。
      musume/blake 大表情高度 42→58。GIF 逐帧时序用总时长均摊（近似，够用）。
      ⚠️ 未在真机确认动画实际播放（静态截图看不出动），待目测。
- [x] 图片 lightbox + 手势（2026-07-21，真机反复调过）：
      **先试原生后定案**——`QLPreviewController` 与 `.quickLookPreview` 修饰符都试过：
      前者嵌 `fullScreenCover` 拿不到关闭栏、后者在滚动列表单元里呈现层级不稳（关闭键一闪）；
      且**两者都没有「拖动图片下滑关闭」**，工具栏自动隐藏也不可控。故看图器**自定义**
      （`ImageLightbox`，已在 CLAUDE.md 记为确认的原生例外）。
      体验：工具栏默认显示 / 单击切换、双指缩放 + 双击、**下滑关闭**（收尾原地淡出 +
      关系统消失动画，避免黑底跟滑与卡顿）、下载（走原始文件、保留 GIF）、长按菜单。
      保存改 PhotoKit（`UIImageWriteToSavedPhotosAlbum` 对动图会静默失败）。
      媒体权限一次加全：Add / 相册读 / 相机 / 麦克风（project.yml，后三个给发照片预备）。
- [x] **BMO emoji**（2026-07-21，移植 refs/android `BmoCodec`+`BmoRenderer`，**已编译、装机待测**）：
      `Media/BmoCodec.swift`：LEB128 varint + zigzag 解码 `(bmoC…)`，manifest 构 compact-id 表。
      ⚠️ compact id 是表下标、**表序必须与编码端一致** → manifest **保序解析**（顶层类目按 JSON 出现
      顺序，JSONSerialization 不保序故顶层 key 单独扫原文；类目内 `items` 数组本有序）。
      `Media/BmoRenderer.swift`：actor，抓部件 PNG（浏览器 UA 过 Cloudflare、磁盘缓存）→
      `UIGraphicsImageRenderer` 63×63 合成（居中平移/旋转/翻转缩放、像素艺术不插值、逐层 HSL）。
      解析层 `(bmoC…)` → `BBInline.bmo`；`InlineText` 流式路径渲染 `BmoImage`。旧式 `(bmo_name)` 仍当文字。
      ⚠️ 待真机确认：表情是否解码正确、渲染位置/颜色是否对（旋转方向、HSL）。
- [x] **媒体画廊 sheet**（2026-07-21，**已编译、装机待测**）：`Media/GalleryView.swift`。
      标题栏左上 `photo.on.rectangle` 打开；`ChatStore.galleryImageURLs()` 扫消息正文 `[img]`（新→旧），
      网格缩略图（RemoteImage）点开进 `ImageLightbox`（经 `GalleryLightbox` 先取缓存解码图）。
- [x] **上传：相册（图片+视频）/ 文件 / 语音**（2026-07-21，**已编译、装机待测**）：
      `Networking/UploadApi.swift`（移植 android `UploadApi`）：图片→`/api/upload`（字段 `image`、带 Bearer），
      其余→`/api/upload/file`（字段 `file`、无鉴权）；响应 URL 归一（{url}/{data:{url}}/{links…} 多形状）。
      Composer「+」菜单：**图片/视频**走 `PhotosPicker(.any(of:[.images,.videos]))`、**视频/文件**走
      `fileImporter`、**语音**走 `VoiceRecorder`（AVAudioRecorder 录 m4a → 文件通道）。
      上传成功按 mime 追加 `[img]/[video]/[audio]/[file=name]` 到草稿，用户照常发送。
      麦克风用途串已扩到「语音消息 + 视频收音」。
      ⚠️ 待真机确认：图片上传需先「授权后端」拿 Bearer，否则被拒；视频/语音上传与播放；权限弹窗。
- [x] **渲染缓存与滚动性能**（2026-07-21）：滚动性能已由**倒置 UITableView**（cell 复用 + 自适应高度）
      根治，原「NSCache + LazyVStack」前提已不成立。渲染缓存分散在各处已就位：`ImageLoader`（解码图
      LRU）、`BmoRenderer`（render/parts/table 三级缓存）、`ChatStore.displayItems`（分组结果缓存）。
      ⚠️ 遗留可选项：BBCode 解析结果目前每个气泡 body 各自 `parse`，可加 `BBCodeCache`（已有文件）复用，
      非阻塞，留待真机复评滚动手感后按需做。
- [x] **视频播放：改用 WKWebView 全屏**（2026-07-22，真机确认可播）：
      **根因**：上传后的视频落在 `lsky.ry.mk/f/…mov`，该主机开 **Cloudflare 托管质询（JS 挑战）**，
      带不带浏览器 UA 都 403（curl 实证拿回的是挑战 HTML 页）。裸 HTTP 客户端（AVPlayer/URLSession）
      无 `cf_clearance` 永远过不去；网页端能播是浏览器解了质询。图片能显示是走了未被质询的路径。
      **对策**：视频消息做成可点卡片 → `WebBridge/WebMediaPlayer.swift`（WKWebView 顶层导航到视频 URL，
      WebKit 渲 media document 内联播、自动过质询）。属例外①（浏览器引擎）扩展，已记 CLAUDE.md。
      音频（语音）若同主机同样会被挡，`AudioBlock` 暂仍走 AVPlayer，待真机确认；若不行同法改。
- [x] **媒体请求统一带浏览器 UA**（2026-07-22）：`ImageLoader`（下载+存盘）、`VideoBlock`/`AudioBlock`
      的 `AVURLAsset` 用 iOS16+ 官方 `AVURLAssetHTTPUserAgentKey` —— 过 Cloudflare 的 UA 检查层。
- [x] **用户反馈修正一批**（2026-07-22）：① 语音入口从「+」挪到输入胶囊右侧动作钮（空文本=麦克风，
      与微信/Telegram 一致）；②「+」文案改「从相册上传 / 从文件上传」（相册含图片+视频）；
      ③ 相册选择改 `.any(of:[.images,.videos])`，相册里的视频也能选、走 `[video]`；
      ④ 有表情时字间距变宽 → `FlowLayout` 间距归 0（逐字 token 不再多空隙），表情自带 1.5pt 留白；
      ⑤ 图片墙分页 → `GalleryView` 直接吃 store、翻到底 `loadOlderIfNeeded` 增补更早图片。
- [x] **撤回消息（接收 + 展示）**（2026-07-22，✅ 真机验证通过）：
      后端 `deleteMessage` 置 `is_deleted=TRUE`、清空正文，广播 `{type:"message_delete",payload:{id}}`
      （只带 id）。iOS：新增 `WsEvent.messageDeleted(id)` + 解码；`ChatStore.applyDeletion` 就地把该条
      改成已撤回（`MessageDTO.markingDeleted()`）、重建列表，不在已加载范围内则忽略（网络刷新自愈）；
      `MessageBubble` 显示灰底斜体墓碑「此消息已撤回」（对齐 preact `.text-content.deleted`）。
      ⚠️ **仅做接收展示**；「长按自己消息 → 主动撤回」（`DELETE /messages/{id}` 带 Bearer）尚未做，
      归入 Phase 3 待补。可补 `message_delete` 解码单测锁形状。

### 第二轮打磨（2026-07-22，✅ 均经用户真机验证通过，相对提交 f7763da）

- [x] **WS 出站事件全量对照后端**：枚举 `hub.broadcast`/`sendToUser` 全集，逐条落定 iOS 处置——
      已处理：`new_messages`/`online_count_update`/`typing_*`/`pong`/`message_delete`/`message_edit`
      （含 `message_updated` 别名）。**明确记为 Phase 3 待建模**（落 `.unhandled` 保留原始帧、不静默吞）：
      `reaction_add`/`reaction_remove`（表情回应）、`read_state_update`（已读）、
      `presence_result`/`presence_update`（在线名单，iOS 仅用人数）、`notification`（通知/@ 推送）。
- [x] **编辑消息实时同步 + 「已编辑」提示**：`WsEvent.messageEdited(MessageDTO)` + 解码；
      `ChatStore.applyEdit` 用后端下发的完整新消息就地替换同 id 那条 → 网页端改消息移动端实时更新。
      气泡下方小号灰字「已编辑」（`isEdited`，撤回态不显示——撤回也写 `edited_at`）。
- [x] **回复引用预览（原缺失，非 Phase 3）**：iOS 此前完全没渲染 `reply_details`（回复正文是
      `[quote=id][/quote]正文`，空引用解析层已丢，被引用内容单独在 `reply_details` 下发）。新增
      `ReplyHeader`：**克制样式**（参 kill-ai-slop：单一强调色细竖线 + 昵称 + 一行预览，**不套卡片、
      文字引用不放头像**）；**引用图片**才出 30×30 缩略图并吞掉冗余「[图片]」文字；颜色随气泡（蓝底白/灰底强调色）；
      点击跳原消息（复用 scrollToMessage）。回复消息一律套气泡。
- [x] **Mask 剧透重做**：点击**揭开/收起**来回切（`SpoilerReveal` 改 toggle）；遮盖/揭开用**同一串
      真实文字**只改前景/背景色（`AttributedString` fg=clear+bg，揭开态淡背景暗示）→ **点击不再重排**。
- [x] **语音录制加暂停/取消/预览**（对照 refs/exyte-chat Recorder + RecordingPlayer）：
      `VoiceRecorder` 状态机 idle→recording⇄paused→draft。录音条：暂停/继续 + 取消 + 停止(转草稿)；
      草稿条：播放/暂停预览 + 取消发送 + 发送(上传)。
- [x] **昵称起始位置**：从贴气泡左(4) 调到 11（4 与对齐正文左缘 18 的折中，用户实测偏好）。
- [-] **气泡连续圆角（超椭圆）**：尝试过自绘尾巴，被用户否掉——**回退到原 `MessageBubbleShape`**
      （Messages 复刻 gist，已验证），颜色未动。exyte 等成熟库其实用无尾纯圆角；如日后要换需动设计，另议。

## Phase 3 — 社交功能

**完成标准**：功能追平 Android 版（推送除外）。到此即"完成"。

> 🛠 **2026-07-22 接手上一轮半成品，修 + 补一批（编译通过 + 全测试通过，⚠️ 待真机验证）**：
> 承接用户反馈的 5 点。根因与改动见下方各条 `[~]`。**均未经真机验证**，故记 `[~]` 不记 `[x]`。

- [~] **回复（quote）** —— 编译通过，待真机。①长按菜单「回复」②**气泡左滑快捷回复**（`MessageBubble`
      横向 `DragGesture`：横向主导才跟手、越阈值触感+触发、回弹；倒置表里物理左滑==本地 +width）。
      输入栏上方显示克制样式引用条（细竖线+昵称+一行预览+关闭）。发送前缀 `[quote=<id>][/quote]`
      （对照 android/preact），**在登记 pending_message 之前拼好**保证 tempId 哈希一致。
- [~] **编辑 / 删除自己的消息** —— 编译通过，待真机。长按菜单「编辑」（预填原文、`PUT /messages/{id}`）、
      「撤回」（`DELETE /messages/{id}`）；均需 Bearer，故仅**本人消息且已授权后端**时出现。
      成功后端广播 `message_edit`/`message_delete`，本地由既有 WS 处置就地更新，不做乐观改。
- [~] **Reactions** —— 编译通过，待真机。picker/chips/WS 增量本已在；本轮**修 bug**：
      `toggleReaction` 早期传 `nickname:""` → 后端 `!nickname` 直接 400，**反应一律失败**。
      改传本人昵称（未知回退 uid）。长按菜单 6 枚快捷表情 + 「更多表情」→ `ReactionPickerSheet`。
- [ ] 应用内通知列表 + 已读 / 全部已读（上一轮已建 `NotificationsSheet`/bell，本轮未动，待验证）
- [ ] 通知跳转到原消息（用 `GET /messages/context/{id}`）
- [~] **全文搜索 sheet** —— 编译通过，待真机。**从诡异的 `.searchable` 抽屉挪进三点菜单**
      → `SearchSheet`（独立搜索框 + 结果列表 + 点击跳转，复用 `scrollToMessage` 基建）。
- [ ] @提及自动补全
- [ ] 用户资料卡（含聊天统计）
- [ ] 按用户屏蔽 + 管理界面
- [ ] 收藏表情
- [~] **typing indicator + presence** —— 编译通过，待真机。**修两处根因 + 补发送**：
      ① 收：typing 帧用户挂 `user.id`/`user.name`（后端 `publicUser`），iOS 早期解 `user.uid`/`nickname`
         → 永远解不出 → 指示器从不显示。改解 `id` + `name??nickname`（对照 preact `presenceHandlers`）。
      ② 「授权」根因：后端 `sendTyping` 前置 `uid && sharePresence`，而 `sharePresence` **只由 WS `join` 帧置真**，
         光 `identify` 不行 → 之前既发不出也（对别人而言）不被广播。补 `WsCommand.join`
         （`DollarsSocket.enablePresence`，断线重连自动重发），登录即开启（默认 `sharePresence=true`）。
      ③ 发：输入栏内容变化 → `store.noteTypingActivity`（首次 typing_start，2.5s 空闲/发送即 stop，对照 android）。
      ⚠️ presence **在线名单**订阅（presence_subscribe/query）仍未做，iOS 只用 online_count。
- [ ] 账户面板（Bangumi 登录态 + JWT 状态）
- [~] **长按操作菜单重做（修「发灰 + 点不动」）** —— 编译通过，待真机。根因：旧实现挂
      `windowLevel=.alert+1` 的独立 `UIWindow`，① `.ultraThinMaterial` 无底层可采样 → 死灰；
      ② 非 key 覆盖窗口里 SwiftUI 手势收不到触摸 → 按下无反应。**改为 App 自身窗口内的 SwiftUI
      覆盖层**（`MessageActionMenu`，暗色蒙层 + 快捷表情条 + 操作列表，材质有内容可采样、命中正常）。
      **移除「转发」**（本项目无转发）。删 `MessageMenuManager`/`MessageMenuOverlayView`。
- [ ] **WS 事件对照复核** —— 本轮逐条核对后端 `hub.broadcast`：`new_messages`/`message_delete`/
      `message_edit`/`reaction_add`/`reaction_remove`/`typing_*`/`online_count`/`pong` 形状均已对上
      （修了 typing 一处字段名）。`read_state_update`/`presence_*`/`notification` 仍按 `.unhandled` 保留。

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
