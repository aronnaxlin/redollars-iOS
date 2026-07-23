# 交接：倒置消息列表滚动卡顿 / 行高抖动 / 气泡截断

> 本文件是一次**专项调试的交接报告**。目标读者是**接手本问题的新会话**（无上下文）。
> 读完本文即可继续，不必重蹈已试过的弯路。配合 `TASKS.md`（进度事实源）与 `CLAUDE.md`（项目约定）看。

## 0. 一句话问题

聊天主列表（**倒置 `UITableView`**，`Features/Chat/InvertedMessageList.swift`）滚动不顺：
- **向下滚（往最新）**：明显**卡顿**。
- **向上滚（翻历史）**：**行高会变化**，气泡（连同头像）**有被截断的风险**。
- 历史上还表现为「果冻屏」（内容滚动中上下抖/乱跳）。

**当前代码是「不重叠但仍卡顿」的可用状态**，可以从这里继续。

## 1. 架构（必读，否则会走错方向）

- 列表是 **倒置 `UITableView`**（`transform = rotate(π)`，每行内容再 `.rotationEffect(180°)` 转正）。
  这是 CLAUDE.md 里**获批的 UIKit 例外②**，照搬 `refs/exyte-chat` 的 `UIList`。**不要**提议改回纯 SwiftUI List/ScrollView（已论证过做不到回底/不乱跳）。
- cell 内容用 **`UIHostingConfiguration { row(item).rotationEffect(180) }.minSize(0).margins(0)`**（SwiftUI 托管，**自适应行高**）。
- 数据用 **`UITableViewDiffableDataSource`** + `snapshot.apply(animatingDifferences:false)`。
- **玻璃悬浮输入栏（Telegram 式）**：`ChatScreen` 里列表 `.ignoresSafeArea(.all, edges:.bottom)` 铺满全屏、
  输入栏在 `ZStack` 内悬浮（随键盘上浮）；列表 `contentInset.top = bottomInset`（旋转后即视觉底部），
  **贴底基准从 `0` 改成 `-adjustedContentInset.top`**。`bottomInset` 由测量得到（见 §3）。
  **⚠️ 卡顿是在做完这个玻璃悬浮改造后才出现的**——强相关，重点怀疑对象。

## 2. 精确症状 & 已确认的事实

- **卡顿在「玻璃悬浮 + contentInset」改造之后才出现**。之前（输入栏在 `safeAreaInset`、列表不铺满、
  `contentInset.top=0`）滚动是顺的。
- 用户实测：**滚动过程中 `bottomInset` 不变**（不是 inset 被反复改导致的抖）。
- 行高**确实在变**——尤其翻历史时。两个来源已知：
  1. **自适应估算**：`estimatedRowHeight` 对高度差异极大的内容（44pt 文字 ↔ 300pt 图片）估不准，
     先按估算摆位、自适应算出真高后**校正** → 内容位移。
  2. **图片加载后 cell 重排**：`MessageImage` 未加载时用占位 `200×150`，加载后换真实比例 → 行高变。
     （已用 `image_meta` + `ImageNaturalSizeCache` 缓解，见 §3，但**未彻底解决**。）

## 3. 已经做了什么（现存于代码里，**别重复**）

- **`bottomInset` 测量**（`ChatScreen`）：`listBottomY = messageList.frame(in:.global).maxY + safeAreaInsets.bottom`
  （真机实测 `.maxY` 只到安全区下边界，要补 Home 指示条高才是真屏幕底），`composerTopY = 输入栏.frame(in:.global).minY`，
  `bottomInset = listBottomY - composerTopY + 8`（+8 是留一点缝）。**这个值是对的**（真机读数 inset≈92）。
- **偏移基准 inset-aware**（`InvertedMessageList`）：`restingOffsetY = -tableView.adjustedContentInset.top`，
  apply/updateUIView/scrollViewDidScroll 全部改用它（对照 exyte `minOffset = -adjustedContentInset.top`）。
- **图片尺寸预热**：解析后端 `image_meta`（`MessageDTO.imageMeta`，`ChatStore.messages` 的 didSet 灌进
  `ImageNaturalSizeCache`），`MessageImage.naturalSize` 优先读它 → 大部分历史图片加载前就有正确尺寸。
- **版本号跳过 O(n)**：`ChatStore.displayItemsVersion` 每次重建 +1；`InvertedMessageList` 收 `itemsVersion`，
  `updateUIView` 里版本没变就**整段跳过 apply**（滚动中列表因在线人数/按钮态频繁重渲染，避免每帧白做 O(n) 比对）。
- **滚动中推迟 apply**：`Coordinator.isScrolling`（`scrollViewWillBeginDragging`→true，
  `DidEndDragging(!decelerate)`/`DidEndDecelerating`/`DidEndScrollingAnimation`→false 并 flush `pendingItems`）。
  滚动期间攒新数据、停下再套用（避免边滚边改列表）。

## 4. 试过但**失败/放弃**的方向（**别再走**）

| 方向 | 结果 |
|---|---|
| `estimatedRowHeight = 60`（固定） | 抖（估算与真高差太多，滚动中校正位移；纯文字也中招） |
| `estimatedRowHeight = 0` | **大翻车**：自适应彻底关闭、cell 塌成 0 高**互相重叠** |
| `estimatedRowHeight = UITableView.automaticDimension`（当前值） | 不重叠，但**仍抖/卡** |
| **精确测高**：离屏 `UIHostingController.sizeThatFits` 预量每行、`heightForRowAt` 返回 | **测出的高偏小、与实际渲染对不齐 → cell 重叠**。测量口径难对齐（安全区/环境/异步内容），判定为**脆弱、放弃** |
| 行高缓存（`willDisplay` 时记 `cell.bounds.height`，`estimatedHeightForRowAt` 返回） | `willDisplay` 时自适应可能还没算完 → 缓存偏矮 → 下一 cell 盖住上一个的**尾巴被截断** |
| 图片 onLoad 发通知清高度缓存刷新 | 随精确测高一起撤了（精确测高放弃后不需要） |

## 5. 现在代码的确切状态（接手基线）

- `InvertedMessageList.swift`：
  - `estimatedRowHeight = UITableView.automaticDimension`，`rowHeight = automaticDimension`（自适应）。
  - **没有** `heightForRowAt`/`estimatedHeightForRowAt`（精确测高已撤）。
  - `apply()` 仍是 diffable snapshot + **非贴底时锚定「最靠近底边的可见行」还原偏移**（`anchorID`/`anchorDelta`，
    用 `rectForRow`）。**⚠️ 翻历史插入更早消息时走这条；这里用到的 `rectForRow` 依赖估算高，很可能是「翻历史行高变/截断」的关键**。
  - 版本号跳过 + 滚动推迟 apply（§3）。
  - 左滑回复用**原生 `leadingSwipeActionsConfigurationForRowAt`**（已顺滑，别动）。
- `ChatScreen.swift`：玻璃悬浮输入栏 + `bottomInset` 测量 + 回底钮 `padding(.bottom, bottomInset+12)`。
- `ChatStore.swift`：`displayItems` + `displayItemsVersion`；`messages` didSet 预热图片尺寸。
- `MessageContent.swift`：`MessageImage.naturalSize` 读 `ImageNaturalSizeCache`；`ImageNaturalSizeCache.populate(from:)`。
- `MessageDTO.swift`：新增 `imageMeta: [String: ImageMeta]?`（`image_meta`）。

## 6. 给新会话的**方向建议**（重点看 refs）

用户明确要求「**换方向找思路 + 多看 refs**」。几条值得深挖：

1. **★ 最可疑：`apply()` 的锚定还原 + diffable，在有 contentInset/估算高时不精确。**
   `refs/exyte-chat/Sources/ExyteChat/Views/UIList.swift` 用的是 **`reloadData` + 精确偏移保存**
   （存 `firstVisibleIndexPath` + `rectForRow.minY` + `contentOffset`，reloadData 后按同一行重算 newOffset），
   且整段包在 `CATransaction.setDisableActions(true)` 里。**我们用 diffable snapshot + 锚定 delta，可能没它精确**。
   → 可以考虑**把 apply 改成 exyte 那套精确偏移保存**，或至少对照它的 `updateTable*` 系列函数（约 200–260 行、
   `updateTableNoAnimation` / offset 保存那段）逐行核对差异。

2. **翻历史（往上/往旧）时的插入**：exyte 在 `performOlderPagination` / offset 保存上做得很细。
   我们的 `loadOlderIfNeeded` → `apply` 往高 index 插入 → 锚定还原。对照 exyte 看是否需要在插入前后
   精确锁 `contentOffset`（用真实 `rectForRow`，且插入的是**视口外**的行、理论上不该动视口——但估算高会让 `rectForRow` 不准）。

3. **Telegram 路线**：`refs/telegram-ios`（`submodules/TelegramUI/.../ChatHistoryListNode*`、`ChatMessage*ItemNode`）。
   Telegram 对每条消息**精确计算布局尺寸**（不靠 UITableView 自适应估算），这是它顺滑的根。工程量大，但值得看它
   **如何组织「列表 inset = 输入面板 + 键盘」+ 精确行高**，印证方向。

4. **图片行高的彻底解法**：`image_meta` 已接，但（a）新 WS 消息可能没带；（b）`image_meta` 的 url key 是否和
   BBCode `[img]url[/img]` 的 url **完全一致**没验证过（可能归一化差异导致 cache miss，图片仍 onLoad 后重排）。
   → 验证 key 是否命中；未命中就修 url 归一，让图片**加载前**就有真高。

5. **是否非要 contentInset？** 卡顿与「玻璃悬浮 + contentInset」强相关。可评估其它实现玻璃透视的路子
   （例如输入栏高度固定时用别的方式让内容延伸到其后），或确认卡顿是否本质来自「全屏列表可见 cell 变多 → 自适应估算更频繁」。

6. **别再试**：精确测高（§4）、`estimatedRowHeight=0`、`willDisplay` 记高度缓存。

## 7. 环境 / 构建 / 部署（真机）

- 真机：iPhone16,2，devicectl 标识符 **`B2248635-9869-5379-ABC9-7E37F2A6C3C9`**（设备名显示为 "Galaxy S24 Ultra"，
  实为 iPhone），硬件 UDID `00008130-00146429218A001C`。Team `VZ6Y74S52H`，证书 `me@aronnax.site`。
- 先 `uname -s` 确认 Darwin（CLAUDE.md 硬规则）。工程用 **xcodegen** 生成（改了文件增删要 `xcodegen generate`）。
- 构建 + 装 + 起：
  ```
  xcodebuild -project ReDollars.xcodeproj -scheme ReDollars \
    -destination 'id=00008130-00146429218A001C' -configuration Debug \
    -allowProvisioningUpdates DEVELOPMENT_TEAM=VZ6Y74S52H build
  APP=$(find ~/Library/Developer/Xcode/DerivedData/ReDollars-*/Build/Products/Debug-iphoneos -name ReDollars.app -maxdepth 1|head -1)
  xcrun devicectl device install app --device B2248635-9869-5379-ABC9-7E37F2A6C3C9 "$APP"
  xcrun devicectl device process launch --device B2248635-9869-5379-ABC9-7E37F2A6C3C9 mk.ry.redollars
  ```
- **真机无法命令行截屏**（未装 idevicescreenshot）。要看真机画面只能**让用户截图/读数**。
  之前靠在屏幕上放调试文字（黄底红字 overlay 读 `bottomInset` 等）让用户报数，很有效——可复用这招。
- 模拟器（`CE5013B2-983F-4679-AFD6-5D9660B7A3EF`，iPhone 17 Pro）能截屏但**滚动手感/卡顿看不出**，
  且需登录才有真实消息。诊断布局（如列表是否铺到屏幕底）可临时把 `tableView.backgroundColor = .systemRed` 截图看。

## 8. 复现要点

- 内容要「杂」：混排大图 / 终端截图 / 纯文字 / 回复引用（高度差异大才明显）。
- 活跃聊天室（消息一直来）更容易触发「向下滚卡顿」。
- 翻历史（往上滚触发 `loadOlderIfNeeded` 分页）更容易触发「行高变 / 气泡截断」。
