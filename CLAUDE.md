# Re:Dollars iOS — 项目约定

开发蓝图见 `IOS_APP_SPEC.md`，进度台账见 `TASKS.md`，接口实测结论见 `VERIFICATION.md`。参考实现在 `refs/`（android 为功能蓝本，backend 为接口事实源），86 个 iOS skills 在 `skills/`。

## 📋 TASKS.md 维护（每次开发都要做）

`TASKS.md` 是**唯一的进度事实源**，必须与真实进度保持同步：

- **开工前**：先读 `TASKS.md` 确认当前阶段和下一项任务，不要凭记忆或猜测挑活干。
- **动手时**：把要做的那项标记为 `[~]` 进行中。
- **完成后**：标记 `[x]`，并更新文件顶部的「最后更新」日期与「当前阶段」。
- **遇阻时**：标记 `[!]` 并在「阻塞项」表里写清楚**阻塞了什么**和**解除条件**。
- **改变计划时**：放弃的任务移到「已放弃 / 不做」并注明原因，不要直接删掉 —— 保留决策痕迹。
- 发现的新任务随时补进对应 Phase；产生的开放问题记进「待决定」。

状态图例：`[ ]` 未开始 · `[~]` 进行中 · `[x]` 已完成 · `[!]` 阻塞 · `[-]` 已放弃。

**只在真实完成后才标 `[x]`**。未经编译验证的代码不算完成（见下方平台检查规则），应保持 `[~]` 并注明"未编译验证"。

## 分发方式：自用，不上架

本项目**不上架 App Store，也不走 TestFlight**，只用 Xcode 直装自己的设备。因此**不做**：隐私清单与隐私标签、审核合规、ASO 相关的一切。相关 skills（`app-store-review`、`app-store-optimization`、`metrickit`）不要使用。详见 `IOS_APP_SPEC.md` §2.1。

**推送通知待定**（§2.2）：取决于能否拿到 Apple 开发者团队席位。**Phase 3 之前一律不投入精力**，不要主动开始做。若要做，方案是直连 APNs（不引 Firebase SDK），改动清单在 `TASKS.md` Phase 4 末尾。

## ⚠️ 平台检查（硬性规则）

**凡是涉及 Xcode 工程创建、编译（xcodebuild / swift build）、SwiftUI Preview、模拟器、真机调试、UI 截图验证、单元测试运行等任何需要 Apple 工具链的操作：先执行 `uname -s` 确认当前系统。**

- 结果是 `Darwin`（macOS）→ 正常继续。
- 结果不是 `Darwin`（如 Linux）→ **立即停下**，明确告诉用户"当前环境是 XXX，无法进行 iOS 编译/UI 验证，请切换到 macOS 环境后继续"。**不要**尝试任何替代方案（交叉编译、装 Swift Linux 工具链模拟、跳过验证直接宣称代码可用等）。
- 在非 macOS 环境下允许做的事：读写 Swift 源码与文档、分析参考实现、用 curl 等验证后端 REST/WS 接口、写测试代码（但不运行）。写完未经编译的代码要明确标注"未编译验证"。

## UI 技术路线

- **SwiftUI-first**：所有 UI 一律用 SwiftUI 实现，不新建 UIKit ViewController/View。
- 已批准的 UIKit 桥接例外（各自 `UIViewRepresentable` 包装、逻辑收敛在自身文件/目录内）：
  1. `WKWebView`（Bangumi 登录 + 同源发帖桥 + rymk-auth popup + **Cloudflare 托管质询后主机的视频播放** `WebMediaPlayer`），收敛在 `WebBridge/`。原因：lsky.ry.mk 等媒体主机在 Cloudflare 质询后，AVPlayer/URLSession 无 `cf_clearance` 过不了，只有浏览器引擎能解质询播放。
  2. **倒置消息列表** `Features/Chat/InvertedMessageList.swift`（包 `UITableView`）。原因：纯 SwiftUI `ScrollView`/`LazyVStack` 的回底靠估算未实例化行高、必然滚不到深处的底，且顶插历史/底来新消息会推动视口造成乱跳——这是 SwiftUI 的固有短板，无原生解。照搬业界最成熟的 SwiftUI 聊天库 `refs/exyte-chat` 的做法：整表 180° transform、行内容再转回、最新消息恒在 `contentOffset.y==0`。**已与用户确认**。
  3. **消息行内容 UIKit 精确布局**（`Features/Chat/MessageLayout/` + `Features/Chat/Cells/`，Telegram 式）。原因：SwiftUI 内容塞 UITableView 的行高三难无解——自测高被滚动中反复重测（每条消息在自己高度内乱跳）、离屏测量与真机渲染口径对不齐（钉死必截断，带头像/引用的行实测稳定少算 ~33pt）、冻结真机高又有首帧估算差（间距忽大忽小）。照 `refs/telegram-ios` asyncLayout 两段式：`MessageLayoutEngine` 纯函数同一次计算产出行高与全部子元素 frame（TextKit 测高与渲染同配置）→ 刚体滚动、不截断（模拟器实测拖动中 contentSize 恒定）。全屏页（大图/视频/sheet）仍是 SwiftUI。施工方案 `CHAT_UIKIT_PLAN.md`。**已与用户确认**。
- 新增任何其他 UIKit 依赖前必须先与用户确认。

## 其他约定

- **能用原生就用原生**：优先用系统/框架现成能力（SwiftUI 修饰符、QuickLook、AVKit、PhotoKit、PhotosPicker…），不手搓已有成熟实现的东西。手搓前先确认没有原生方案。
  - **已确认的例外：看大图查看器是自定义 SwiftUI 实现**（`Media/ImageLightbox.swift`）。原因：产品要的是 Photos/Telegram 式体验——工具栏默认显示、点一下隐藏、**拖动图片下滑关闭**。`QLPreviewController`（及 `.quickLookPreview` 修饰符）都**没有拖动下滑关闭**，工具栏自动隐藏也不可控，故此处原生给不了、必须自定义。已与用户确认。
- Swift 6 strict concurrency 全程开启。
- 语义不确定时以 `refs/android` 为准（真机验证过）；接口形状以 `refs/backend/src/http/router.ts` 为准。
- 动手写某模块前先读对应 `skills/<name>/SKILL.md` 的 Common Mistakes 与 Review Checklist。
