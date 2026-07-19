# Re:Dollars iOS — 开发进度

> 本文件是**唯一的进度事实源**。任务状态随开发实时更新，规则见 `CLAUDE.md`。
> 蓝图见 `IOS_APP_SPEC.md`，接口实测结论见 `VERIFICATION.md`。

**状态图例**：`[ ]` 未开始 · `[~]` 进行中 · `[x]` 已完成 · `[!]` 阻塞 · `[-]` 已放弃/不做

**最后更新**：2026-07-20 · **当前阶段**：Phase 0 前置（等待 macOS 环境）

---

## 阻塞项 ⛔

| 项 | 阻塞了什么 | 解除条件 |
|---|---|---|
| [!] 当前开发机是 Linux | 所有 Xcode 工程创建、编译、Preview、模拟器、真机验证 | 切换到 macOS 环境 |
| [!] 缺 `ANDROID_APP_SPEC.md` | Phase 1 部分细节需对照（认证 §3、序列化 §4） | 向 Android 开发者索取（材料 A1） |

---

## Phase 0 — Spike（风险验证）

**目标**：验证三条 iOS 平台特有的风险路径，任何一条不通就地重新设计。**必须在 macOS 上做。**

- [ ] 建最小 Xcode 工程（可弃置代码，不进正式骨架）
- [ ] **S1 WKWebView 登录 + 凭证提取** —— 登录 `bgm.tv`、取 cookie 与 `CHOBITS_UID`、杀 App 重启后会话仍在
- [ ] **S2 WebView 内同源发帖**（★最高风险 R1）—— JS 桥 `POST /dollars?ajax=1` 收到 `{"status":"ok"}`
- [ ] **S3 WS + REST 读路径** —— `URLSessionWebSocketTask` 连 `/ws` + `GET /messages` 用真实数据验证 FlexInt64
- [ ] 产出 `SPIKE.md`（iOS 版结论，记录与 Android 的行为差异）

已在 Linux 上预先完成的部分（见 `VERIFICATION.md`）：
- [x] 后端 REST 端点集合与响应形状实测核验
- [x] WS 协议帧实测（45 秒观测，4 类帧）
- [x] FlexInt64 必要性确认（`timestamp`/`reply_to_id` 实为字符串）
- [x] 发现 `pending_message` 机制，发送流程主路径已改写

## Phase 1 — 聊天核心（MVP）

**完成标准**：能装到手机上，看到实时消息，能发出消息。

- [ ] 正式工程骨架（`IOS_APP_SPEC.md` §3 目录结构）
- [ ] SwiftLint 接入
- [ ] DTO 层 + `FlexInt64`（注意 §4.2 三处实测校正：裸数组、`status` 字段判定、`db_id`）
- [ ] `RestClient`（actor）：messages 分页 / status / confirm
- [ ] `DollarsSocket`（actor + AsyncStream）：identify、心跳、重连、帧解码
- [ ] `MessageRepository`：WS 流 + REST 分页 + 补洞合并（对标 Android 628 行，语义照抄）
- [ ] SwiftData 消息缓存 + 冷启动加载
- [ ] 消息列表 UI（头像/昵称/时间/颜色），BBCode **纯文本子集**
- [ ] `BangumiWebView` + 发帖 JS 桥
- [ ] rymk-auth JWT 登录流 + Keychain 存储
- [ ] 发送闭环：乐观气泡 → `pending_message` → 发帖 → tempId 回填 → 失败重试
- [ ] 测试：DTO 解码 fixture、REST URLProtocol stub、Repository 合并语义

## Phase 2 — 富媒体渲染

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
- [ ] 官方 OAuth 发帖路径是否可行（材料 C1）—— 若可行，WebView 发帖整条路可废弃，架构大幅简化
