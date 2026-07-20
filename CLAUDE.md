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
- 目前唯一被批准的 UIKit 桥接例外：`WKWebView`（Bangumi 登录 + 同源发帖桥 + rymk-auth popup），通过 `UIViewRepresentable` 包装，且逻辑收敛在 `WebBridge/` 目录内。
- 新增任何其他 UIKit 依赖前必须先与用户确认。

## 其他约定

- Swift 6 strict concurrency 全程开启。
- 语义不确定时以 `refs/android` 为准（真机验证过）；接口形状以 `refs/backend/src/http/router.ts` 为准。
- 动手写某模块前先读对应 `skills/<name>/SKILL.md` 的 Common Mistakes 与 Review Checklist。
