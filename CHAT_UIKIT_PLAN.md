# 施工方案：聊天消息改用 UIKit 精确布局（Telegram 式刚体滚动）

> 本文件是**给实现者（可能是另一个工具/新会话，无上下文）的完整施工蓝图**。
> 目标：把聊天消息的**内容渲染从 SwiftUI（UIHostingConfiguration 自测高）换成 UIKit 精确布局**，
> 每行行高在显示前就手算好、与真机渲染完全一致、固定不变 → 达到 Telegram/微信 那种
> 「整块内容像一张长图分区浏览」的**刚体滚动**。
> 配合 `SCROLL_HANDOFF.md`（问题史）、`CLAUDE.md`（项目约定）看。

---

## 0. 为什么要这么做（结论先行）

已用模拟器抓 log 确认的事实：

1. **后端 `GET /messages` 的 `image_meta` 全为 null**（实测 40/40）。图片加载前拿不到尺寸，必然「占位 → 解码后重排一次」。
2. **真机上自适应算出的行高本身是对的**（实测 `cell.frame == 内容 systemLayoutSizeFitting`）。
3. **离屏测量不可靠**：纯文本行能和真机对齐，但带头像/引用/提及的行会被**稳定少算 ~33pt**（`UIHostingController.sizeThatFits` 与 `UIHostingConfiguration` 是两套排版口径；即使换成离屏 `UIHostingConfiguration` cell，含 UIViewRepresentable/异步内容的行仍对不齐）。→ 用离屏值钉死必截断。
4. 因此三种失败模式互斥出现：
   - 纯自测高（照 exyte）：UITableView 滚动中反复重测 cell → contentSize ±80 持续 churn → **每条消息在自己高度内微抖**。
   - 离屏测量钉死：口径对不齐 → **气泡截断**。
   - 冻结真机渲染高：冻结后对，但首帧估算差 + 图片重排 → **间距忽大忽小 / 偶发重叠**。

**根因**：SwiftUI 内容塞进 UITableView，行高只能「自测高（被重测→抖）」或「事先测好钉死（测不准→截断）」，而离屏 SwiftUI 测量对富内容测不准。

**唯一彻底解**（Telegram/微信 的做法）：**内容用 UIKit 画、高度用同一套代码手算**——测高和摆位走同一条路，天然一致；行高固定，滚动中永不重测 → 刚体、不抖、不截断。

**Telegram 参照**：`refs/telegram-ios/submodules/TelegramUI/Components/Chat/ChatMessageTextBubbleContentNode/Sources/ChatMessageTextBubbleContentNode.swift` 的 `asyncLayoutContent()`（约 215 行起）。核心是**两段式**：`layout(constrainedSize) -> (CGSize, apply)`——先纯函数算出精确 `CGSize`（文本高来自 TextKit 的 `TextNode.asyncLayout`/`boundingRect`），再由 `apply` 闭包摆放节点。**同一测量既定高又定位**。我们照搬这个原则（无需搬 AsyncDisplayKit 框架）。

---

## 1. 总体架构：什么变、什么不变

### 不变（保留，别动）
- **`InvertedMessageList` 的表壳**：整表 `transform = rotate(π)`、`contentInsetAdjustmentBehavior = .never`、`insetsContentViewsToSafeArea = false`、悬浮输入框的 `contentInset.top = bottomInset`、贴底基准 `restingOffsetY = -adjustedContentInset.top`、`UITableViewDiffableDataSource`、`captureViewport/restoreViewport`（= exyte `performInsertPreservingOffset`）、滚动生命周期（滚动中推迟 apply）、`scrollToLatestToken/scrollToMessageToken`、左滑回复（`leadingSwipeActionsConfigurationForRowAt`）、长按（`UILongPressGestureRecognizer`）。
- **数据层**：`ChatStore`、`MessageDTO`、`MessageGrouping`（分组/时间分隔/未读线的 `Item` 模型，`isGroupStart/isGroupEnd/isOutgoing`）。
- **BBCode 解析**：`BBCodeParser` → `BBBlock`/`BBInline` 节点树（`BBCodeNode.swift`）、`BBCodeCache`。**只换渲染层，解析层不动**。
- **资源加载**：`ImageLoader`（actor，动图解码）、`AvatarCache`、`ImageNaturalSizeCache`（会话级 URL→尺寸缓存）、`Smilies`（表情 URL 生成）、`BmoRenderer`。
- **全屏 SwiftUI 页面**：`ImageLightbox`、`WebVideoSheet`、各 sheet——这些不在滚动路径里，**继续用 SwiftUI**，需要时用 `UIHostingController` 从承载 VC present。

### 变（本方案的主体）
- **cell 内容**：从 `UIHostingConfiguration { row(item) }` 换成**自定义 `UITableViewCell` 子类 + 一个 UIKit `UIView` 内容视图**。
- **行高**：`heightForRowAt` 返回**预计算的精确高**（不再是 `automaticDimension` 自测高，也不再冻结）。
- **富文本渲染**：`InlineText.swift` 的 SwiftUI `Text`/`FlowLayout` 路径 → **TextKit**（`NSAttributedString` + `NSTextAttachment` 承载行内表情，一次排版既算高又渲染）。

### 新增
- `MessageLayout`：一行的「测量结果」值类型（总高 + 所有子元素 frame），纯函数产出。
- `ChatMessageCell` / `ChatMessageContentView`：UIKit 渲染。
- 各内容块的 UIKit 子视图 + 测高函数。

### 起始状态与清理（Step 0）
- 当前分支 `feat/chat-scroll-rework`，检查点 `a8da2c0`；`InvertedMessageList.swift` 里有**未提交的冻结版 + 调试代码**（`frozenHeight`/`sizingCell`/`measuredHeight`/`SIZEDBG`/`SCROLLDBG`/重叠检查/`imageSizeObserver` 冻结逻辑）。
- **Step 0**：把 `InvertedMessageList.swift` 的行高相关实验代码全部剥掉，回到「纯 exyte 表壳」——即保留上面「不变」列表里的表机制，删掉 `heightForRowAt`/`estimatedHeightForRowAt`/`willDisplay` 冻结/`RowMeasurer`/`sizingCell`/调试打印。cell provider 暂时留空壳，等 Phase 1 换成 UIKit cell。

---

## 2. 核心抽象：`MessageLayout`（两段式的「测量结果」）

一个纯值类型，持有一行渲染所需的**全部几何**。**同一个 `make` 既被 `heightForRowAt` 调用（拿 `totalHeight`），也被 cell 的 `apply` 调用（拿各 frame 摆位）** —— 这是「高==渲染」的保证。

```swift
struct MessageLayout {
    let totalHeight: CGFloat
    let width: CGFloat
    // 各子元素相对 cell 内容视图（未旋转坐标系）的 frame；不存在的元素为 nil/.zero
    var nicknameFrame: CGRect?        // 组首昵称
    var avatarFrame: CGRect?          // 组末头像
    var bubbleFrame: CGRect           // 气泡背景（媒体消息可为空区）
    var hasTail: Bool                 // 组末带尾
    var isOutgoing: Bool
    var blockFrames: [BlockFrame]     // 每个 BBBlock 的 frame + 该块的排版产物（见下）
    var replyHeaderFrame: CGRect?     // 回复预览
    var reactionBarFrame: CGRect?
    var editedLabelFrame: CGRect?
    var failureRowFrame: CGRect?
    // 富文本块附带已排好的 attributed + TextKit 布局，避免重复排版
}

struct BlockFrame {
    let frame: CGRect
    let kind: RenderKind   // .text(TextLayout) / .image(displaySize) / .grid(...) / .video / .audio / .file / .code / .quote(MessageLayout 递归)
}
```

**产出函数（纯函数、无副作用）**：
```swift
enum MessageLayoutEngine {
    static func make(item: MessageGrouping.Item,
                     width: CGFloat,
                     imageSizes: (String) -> CGSize?,   // 读 ImageNaturalSizeCache
                     metrics: LayoutMetrics) -> MessageLayout
}
```
`LayoutMetrics` 收敛所有常量（字体、padding、maxBubbleWidth=气泡最大宽、avatar 30、image maxWidth 260 / maxHeight 320、组首上留白 8 / 组内 3 等，全部照抄 `MessageBubble.swift`/`MessageContent.swift` 现值，见 §3）。

**缓存**：`[LayoutKey: MessageLayout]`，`LayoutKey = (item.id, item 内容 hash, width)`。失效时机：宽变、内容变（reaction/编辑/乐观回填）、某图片学到真实尺寸。缓存命中 `heightForRowAt` 即 O(1)。

**分隔行**（`timeSeparator`/`unreadDivider`）也各有固定/可算高度，同样进这套（或单独简单分支）。

---

## 3. 各内容类型的 UIKit 布局与测高（逐一，照抄现有样式）

> 现有样式的**事实源**：`MessageBubble.swift`（气泡/头像/昵称/组间距/气泡形状）、`MessageContent.swift`（各块）、`InlineText.swift`（富文本/表情）。下面每项给「怎么画 + 怎么精确测高」。

### 3.1 富文本段落 `paragraph([BBInline])` —— **最难、最关键**
现状：`InlineText` 两条路径（纯文本单 `Text`；含表情/斜体走 `FlowLayout` 逐 token）。这是抖动/测不准的重灾区。

**改为 TextKit 统一路径**：把整段 `[BBInline]` 编译成**一个 `NSAttributedString`**：
- `.text` → 普通字符；`.lineBreak` → `\n`。
- `.styled(.bold)` → 字体加粗 trait；`.underline`/`.strikethrough` → 对应 attribute。
- `.styled(.italic)`（**CJK 无斜体变体**）→ 用 `NSAttributedString.Key.obliqueness`（伪斜体，值约 0.2）替代现在的几何 shear。
- `.mention` → `@name`，加 `.link`（bgm 用户页）+ 前景色 + 粗体。
- `.link`/`.mediaPlaceholder` → `.link` + 前景色 + 下划线。
- `.hashtag` → `#tag` + 前景色。
- `.mask`（剧透）→ 同一串真实文字，未揭开时 `foregroundColor=.clear` + `backgroundColor=遮罩`，揭开时改背景色。**字形不变 → 点开不重排**（照抄现有 `InlineText.attributed(for: .mask)` 思路）。
- `.smiley` / `.bmo`（**行内动图**）→ `NSTextAttachment`：
  - 尺寸**按 `isLarge` 先定死**（small 22 / large 58，宽=高×aspect，未知 aspect 先按 1:1 占方块），attachment.bounds 固定。
  - 图未加载时用透明占位（同尺寸）；`ImageLoader` 加载完后**只换 attachment 的图、尺寸不变** → **永不改行高**（这是关键：表情异步加载不引起重排）。
  - 动图：attachment 显示首帧即可（或换成自绘 attachment 播放，二期）。
- **换行/CJK 断字**：TextKit 原生处理，删掉现在手写的 `tokenize`/`isCJK`。

**测高与渲染同源**：
- 测高：`NSTextLayoutManager`（TextKit2）或 `NSLayoutManager.usedRect(for:)`（TextKit1）在给定气泡内宽下算 `usedRect.height`（含 attachment 行高）。**这个高就是渲染高**。
- 渲染：用**同一套 attributed + 同一约束宽**喂给一个 `UITextView`（`isEditable=false`、`isScrollEnabled=false`、`textContainerInset=.zero`、`textContainer.lineFragmentPadding=0`），或自绘 `NSTextLayoutManager` 到一个 `UIView`。二者只要「排版参数一致」就与测高一致。
- **文本选择**：`UITextView(isSelectable:)` 可开，但会和长按覆盖菜单/滚动手势冲突（见 §7、`MessageBubble.swift` 注释里踩过的坑）。**默认关闭选择**，长按走列表统一菜单（现有行为）。

### 3.2 单图 `image(BBImage)`（`MessageImage`，maxWidth 260、maxHeight 320）
- `displaySize`：读 `imageSizes(url)`（`ImageNaturalSizeCache`，去 query 归一键）。有真尺寸 → `min(w,260)`，按比例，超 320 再按高回算宽（照抄 `MessageImage.displaySize`）。
- **无尺寸时**（image_meta=null 常态）：先用占位尺寸预留（如 200×150 或固定 4:3）。渲染 `UIImageView`/`AnimatedImageView` 加载；`ImageLoader` 解码后经 `ImageNaturalSizeCache.record` 学到真尺寸 → 发 `.imageNaturalSizeDidChange` → **只失效该行 layout + 定点更新该行行高**（见 §5、§6）。这是**唯一**不可避免的一次重排，之后该 URL 全程刚体。
- `masked` → 覆盖 `.ultraThinMaterial` 遮罩 + 「显示图片」，点一下揭开（改状态，尺寸不变）。
- 圆角 14。

### 3.3 多图网格 `imageGrid([BBImage])`（`MediaGrid`）
- 2 张 → 2 列每格 118；≥3 张 → 3 列每格 78；间距 4。行数 `ceil(n/cols)`。**高度纯几何、确定**。方块缩略图（`scaleAspectFill` 裁切），无重排。

### 3.4 视频 `video(url)`（`VideoBlock`）
- 固定 16:9 卡片，maxWidth 260 → 高 = 260×9/16。黑底 + 播放图标 + 「视频」。点开 `WebVideoSheet`。**固定高**。

### 3.5 音频 `audio(url)`（`AudioBlock`）
- 胶囊行：播放/暂停图标 + 「音频」，`padding(h14,v8)`。**固定高**（图标 title2 + padding）。点击 toggle `AVPlayer`。

### 3.6 文件 `file(url,name)`（`FileRow`）
- 圆角 10 行：doc 图标 + 文件名（1 行截断）。`padding(h14,v8)`。**固定高**。点击 `openURL`。

### 3.7 代码 `code(String)`（`CodeBlock`）
- 等宽字体、圆角 10、内部**横向滚动**。高 = 单行等宽行高 + padding 20（现状是单行不换行、横向滚）。用一个横向 `UIScrollView` + `UILabel`。**高确定**。

### 3.8 引用块 `quote(id, blocks)`（`QuoteBlock`，消息正文里的 `[quote]`）
- 左竖条 3pt + 内部**递归** `blocks`（多为段落，降级样式）。递归调用 `MessageLayoutEngine.make`（或一个 block 序列布局子函数）算内部总高，加 padding 8 + 背景圆角 8。

### 3.9 回复预览 `ReplyHeader`（`reply_details`，与 §3.8 不同，来自 DTO）
- 细竖条 2pt +（有图时）30×30 缩略图 + 昵称（1 行）+ 预览文字（`previewText` 已截 ≤40 字，≤2 行，**不省略号**）。预览文字高用 TextKit 测。点击 → `onJumpToMessage`。

### 3.10 反应条 `ReactionBar`（`message.reactions`）
- 一排 reaction chip（emoji + 计数），**流式换行**。每 chip 固定高，按气泡宽排布算行数 → 高 = 行数 × 行高。点击 chip → `onToggleReaction`。当前用户参与的高亮。

### 3.11 昵称（组首，非己方）
- `item.isGroupStart && !isOutgoing` → 1 行 caption2，发送者色（`message.color`），`padding(.leading, 11)`。**固定 1 行高**。

### 3.12 头像（组末，非己方）
- `item.isGroupEnd && !isOutgoing` → 30×30 圆形（`AvatarView`/`AvatarCache`），**底部对齐**气泡。非组末 → 占 30 宽空位。

### 3.13 编辑/失败/撤回态
- `isEdited && !isDeleted` → 「已编辑」caption2 小行。
- `failureReason + tempID` → 一行：原因 + 「重试」+「删除」按钮。
- `isDeleted` → 灰底斜体「此消息已撤回」墓碑气泡（不解析正文）。
- 各为固定/可算小高度。

### 3.14 气泡形状 `MessageBubbleShape`
- **直接复用**现有 `path(in:)`（连续贝塞尔，含尾/无尾、左右）。画进 `CAShapeLayer` 作气泡背景。**纯媒体消息（`isMediaOnly`）不套气泡**（`MessageContent` 的 `isMediaBlock` 全满足时）。气泡背景色：己方 `.tint`，他方 `.systemFill` 三级（对应 `.fill.tertiary`）。
- 水平内边距 `leadingPad/trailingPad` 照抄（有尾 12/17，无尾对称 14）。

### 3.15 分隔行
- `timeSeparator(date)` → 居中 caption2（`TimeSeparatorFormat.label` 现成），`padding(.vertical,10)`。
- `unreadDivider` → 两侧细线 + 「以下是新消息」。
- 固定/可算高。

---

## 4. Cell 实现

```swift
final class ChatMessageCell: UITableViewCell {
    private let content = ChatMessageContentView()   // 自定义 UIView
    override init(style:reuseIdentifier:) {
        super.init(...)
        backgroundColor = .clear
        selectionStyle = .none
        contentView.addSubview(content)
        // ⚠️ 整表旋转了 π，cell 内容要转回来（替代 SwiftUI 的 .rotationEffect(180)）
        content.transform = CGAffineTransform(rotationAngle: .pi)
        contentView.preservesSuperviewLayoutMargins = false
        contentView.layoutMargins = .zero
    }
    func configure(item: MessageGrouping.Item, layout: MessageLayout, callbacks: MessageCallbacks) {
        content.frame = contentView.bounds
        content.apply(item: item, layout: layout, callbacks: callbacks)
    }
    override func prepareForReuse() { super.prepareForReuse(); content.cancelAsyncLoads() }
}
```

`ChatMessageContentView.apply(...)`：按 `layout` 的各 frame **直接摆放**子视图（气泡 CAShapeLayer、文本 UITextView、UIImageView、reply/reaction/头像/昵称…）。**不用 Auto Layout**，全 frame-based（和测高同源、零歧义）。旋转已在 cell 层做，内部按正常坐标摆。

复用池：图片/文本视图对象池化，`prepareForReuse` 取消 `ImageLoader` 任务。

---

## 5. 与表格集成（`InvertedMessageList` 改动）

- **cell provider**：`dequeue(ChatMessageCell)` → 取 `layout = layoutCache.layout(for: item, width: tableView.bounds.width)` → `cell.configure(item, layout, callbacks)`。
- **`heightForRowAt`**：`return layoutCache.layout(for: item, width:).totalHeight`。**精确、固定 → 刚体**。
- **`estimatedHeightForRowAt`**：返回缓存值或按类型的廉价粗估（只影响滚动条；因为真高精确，估算误差不造成可见抖）。
- **删除**：`automaticDimension` 自测高、冻结、离屏 `RowMeasurer`、`willDisplay` 抓高、imgflush 那套。
- **图片学到尺寸的定点重排**：监听 `.imageNaturalSizeDidChange` → 找到引用该 URL 且已缓存 layout 的行 → 失效其 layout → `captureViewport` → `tableView.performBatchUpdates(nil)`（或对该 indexPath `reconfigure`+高度刷新）→ `restoreViewport`。**只动这些行的高，其余刚体**。滚动中可攒批、停手再做（避免滚动中重排）。
- **内容变化（reaction/编辑/乐观回填）**：`apply()` 里对 `changed` 行失效 layout 缓存即可，diffable `reconfigureItems(changed)` 会用新 layout 重配 + 新高。

---

## 6. 图片尺寸（image_meta=null）处理策略

- **默认**：占位预留 → 解码学真尺寸 → 定点重排一次（§5）。之后该 URL 会话内刚体。可接受（Telegram 无服务端尺寸时也会重排一次）。
- **可选增强（消掉这一次重排）**：图片**加载前**先发一个 `Range: bytes=0-1023` 的 GET 只取头部，解析 WebP/PNG/JPEG 的宽高（都在文件头几十字节内），写入 `ImageNaturalSizeCache`，这样 layout 一出生就有真尺寸。代价是每图一个轻量 range 请求。**建议先不做**，占位重排够用；体验不满意再上。
- **本地发送的图**：`ChatScreen` 已在上传时 `ImageNaturalSizeCache.record` 预热（保留）。

---

## 7. 交互映射（现有能力一个都不能丢）

cell 无 SwiftUI 环境，全部通过 `MessageCallbacks`（闭包集）上抛，由 `InvertedMessageList` 转给上层（`ChatScreen` 已有对应处理）：

| 交互 | 现状 | UIKit 做法 |
|---|---|---|
| 点图片看大图 | `fullScreenCover(ImageLightbox)` | UIImageView 上 `UITapGestureRecognizer` → 回调上抛 → 上层 present `ImageLightbox`（`UIHostingController`）。图未加载禁用。 |
| 点链接/提及/话题 | AttributedString `.link` | UITextView 上 tap 手势 → `layoutManager.characterIndex(for:)` → 取该字符 `.link` attribute → 路由（openURL / 跳消息）。 |
| 点回复预览跳转 | `onTapGesture` | reply header 视图 tap → `onJumpToMessage(replyToID)`。 |
| 点 reaction | `onToggleReaction` | chip 视图 tap → 回调。 |
| 长按消息菜单 | 列表级 `UILongPressGestureRecognizer` 上报 cell frame | **保留**（列表已有）。菜单靠 `lookup[id]` 取 message。 |
| 左滑回复 | `leadingSwipeActionsConfigurationForRowAt` | **保留**。 |
| 剧透揭开 | `onTapGesture` toggle | 文本视图 tap 命中 mask 区间 → toggle 该消息 `revealSpoilers`（存 coordinator/layout 缓存）→ 只改颜色 attribute，尺寸不变、不重排。 |
| 视频/音频/文件 | Button | 各卡片视图 tap → present 播放器 / `openURL`。 |

**长按 vs 点击 vs 文本选择 的手势仲裁**：沿用现状——**cell 内不加会与列表 pan 竞争的手势**（`MessageBubble.swift` 有注释：每 cell 一个 DragGesture 会让滚动一顿一顿）。点击类用 `UITapGestureRecognizer`（不拦截滚动），长按用列表统一识别器。

---

## 8. 主题 / 深浅色 / 动态字体

- 颜色全用 `UIColor` 语义色（`.label`/`.secondaryLabel`/`.systemFill` 层级/`tintColor`/发送者 hex 色）。
- **trait 变化**（Dynamic Type、深浅色切换）→ **清空 layout 缓存 + `reloadData`**（重排一次）。字体大小进 `LayoutMetrics`，随 `preferredContentSizeCategory` 变。

---

## 9. 分阶段施工（每阶段可独立编译 + 真机验证）

- **Phase 1（骨架，验证架构）**：`ChatMessageCell` + `ChatMessageContentView` + `MessageLayoutEngine`，**只渲染**：纯文本段落（TextKit）+ 昵称 + 头像 + 气泡形状 + 组间距 + 分隔行。接 `heightForRowAt`。→ **纯文字会话应刚体、不抖、不截断**。这一步就能证明整条路走通。
- **Phase 2**：单图 + 网格 + §5/§6 的「学到尺寸定点重排」。
- **Phase 3**：回复预览、反应条、编辑/失败/撤回、引用块、代码、视频/音频/文件。
- **Phase 4**：交互（大图、链接/提及跳转、长按、左滑、剧透、播放器）。
- **Phase 5**：打磨（动态字体、深色、CJK 伪斜体 obliqueness、mask、动图播放）。

**每阶段都跑**：模拟器抓 log 验刚体（见 §10）+ 截图验无截断/重叠 + 真机验手感。

---

## 10. 验证方法（沿用本次抓 log 的手段）

- **刚体判据**（DEBUG，`scrollViewDidScroll` 打 `off=? size=?`）：匀速慢拖时 **contentSize 恒定**（不再 ±80 churn）、offset 单调。这是「刚体」的客观信号。
- **无截断/重叠**（DEBUG，滚动停下时）：可见行 `rectForRow.height == cell 内容需要高`；相邻行 `rectForRow` 不重叠。
- **构建/装/起（真机）**，设备见 `SCROLL_HANDOFF.md` §7（devicectl id `B2248635-9869-5379-ABC9-7E37F2A6C3C9`，team `VZ6Y74S52H`）。真机看手感（模拟器看不出卡顿/抖）。
- **模拟器可免登录看真实消息**（REST 首屏公开可读），适合测布局。

---

## 11. 风险与需**你**先确认的决策

1. **工作量集中在 §3.1 富文本 TextKit 化**（表情 attachment、提及/链接命中、CJK 伪斜体、mask）。这是大头。
2. **TextKit1 vs TextKit2**：建议 TextKit2（`NSTextLayoutManager`）或直接 `boundingRect(with:options:.usesLineFragmentOrigin, context:)` 测高；渲染用非滚动 `UITextView`。三选一需定。
3. **文本选择要不要**：现状支持整段选择；UIKit 开选择会和长按菜单冲突。**建议关**（长按走覆盖菜单）。确认。
4. **代码块横向滚动嵌在固定高 cell 内**（cell 内一个横向 `UIScrollView`），确认可接受。
5. **图片 range 预取尺寸**（§6 增强）先不做，确认。
6. **全屏页仍用 SwiftUI**（Lightbox/视频/各 sheet 用 `UIHostingController` present），确认。
7. 这是 **CLAUDE.md 第 3 个 UIKit 例外**（前两个：WebBridge WKWebView、倒置表）。已获你口头授权，落地时把理由补进 `CLAUDE.md` 的「已批准 UIKit 例外」清单。

---

## 12. 交付物清单（实现完成时应有）

- `Features/Chat/MessageLayout/`：`MessageLayout.swift`、`MessageLayoutEngine.swift`、`LayoutMetrics.swift`、`LayoutCache.swift`。
- `Features/Chat/Cells/`：`ChatMessageCell.swift`、`ChatMessageContentView.swift`、各块子视图（`TextContentView`/`ImageContentView`/`GridContentView`/`ReplyHeaderView`/`ReactionBarView`/`SeparatorView`…）+ `BubbleBackgroundLayer`（复用 `MessageBubbleShape`）。
- `Features/Chat/BBCode/AttributedBuilder.swift`：`[BBInline] → NSAttributedString`（含 attachment/link/obliqueness/mask）。
- `InvertedMessageList.swift`：改 cell provider + `heightForRowAt` + 图片定点重排；删自适应/冻结。
- 保留并复用：`ImageLoader`/`AvatarCache`/`ImageNaturalSizeCache`/`Smilies`/`BmoRenderer`/`ImageLightbox`/`WebVideoSheet`/`MessageBubbleShape`/`MessageGrouping`/`BBCodeParser`。
- 旧文件去留：`MessageBubble.swift`/`MessageContent.swift`/`InlineText.swift`/`FlowLayout.swift` 的 SwiftUI 渲染在全部内容类型迁移完成后删除（`MessageBubbleShape` 挪走保留）。
- 用 `xcodegen generate`（增删文件后必跑）。
