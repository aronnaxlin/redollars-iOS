import SwiftUI

/// 文本工具面板的固定尺寸。
///
/// 高度全是常量，不靠运行时测量：首次打开时就知道要长到多高，不会先量后跳。
enum ComposerToolsMetrics {
    static let rowHeight: CGFloat = 36
    static let rowSpacing: CGFloat = 4

    /// 双行卡片里，输入行上方原有的留白。工具展开后由工具块自己的底距顶替。
    static let cardRestingTopPadding: CGFloat = 8
    static let cardToolsTopPadding: CGFloat = 6
    static let cardToolsBottomPadding: CGFloat = 4
    static let cardDividerHeight: CGFloat = 1
    static let cardDividerBottomPadding: CGFloat = 6
    static let cardCornerRadius: CGFloat = 22

    static let pillVerticalPadding: CGFloat = 4
    static let pillGap: CGFloat = 6
    static let pillCornerRadius: CGFloat = 18

    static func barHeight(showsLinkRow: Bool) -> CGFloat {
        showsLinkRow ? rowHeight : rowHeight * 2 + rowSpacing
    }

    /// 工具展开后，输入栏顶端比收起时高出多少。
    static func growth(barHeight: CGFloat, layout: ComposerLayoutMode) -> CGFloat {
        switch layout {
        case .double:
            cardToolsTopPadding + barHeight + cardToolsBottomPadding
                + cardDividerHeight + cardDividerBottomPadding - cardRestingTopPadding
        case .single:
            barHeight + pillVerticalPadding * 2 + pillGap
        }
    }
}

/// 开合时间线：一个 0…1 的进度推出面板高度和工具透明度。
///
/// 所有会动的东西都读同一个进度，快速来回切换时只是进度掉头，不会叠出两段动画。
/// 展开时卡片先长到位，工具再淡入；收起时反过来，工具先淡掉，卡片再落下。
struct ComposerToolsTimeline: Equatable {
    var progress: Double
    var reduceMotion: Bool

    /// 卡片长高的比例。「减弱动态效果」下不做位移，只留淡入淡出。
    var expansion: CGFloat {
        if reduceMotion { return progress > 0 ? 1 : 0 }
        return Self.smoothstep(progress / 0.7)
    }

    var toolsOpacity: Double {
        reduceMotion ? min(max(progress, 0), 1) : Self.smoothstep((progress - 0.4) / 0.6)
    }

    static func animation(reduceMotion: Bool) -> Animation {
        .linear(duration: reduceMotion ? 0.15 : 0.28)
    }

    private static func smoothstep(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}

/// 双行卡片的底面。画在两行控件**背后**，只有顶边随工具展开向上长。
///
/// 控件不能放进这块玻璃里面：玻璃容器移动时会带着子视图走，`Aa` 和输入框就跟着晃。
struct ComposerCardSurface: View, Animatable {
    var progress: Double
    var barHeight: CGFloat
    let reduceMotion: Bool

    nonisolated var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(progress, barHeight) }
        set { (progress, barHeight) = (newValue.first, newValue.second) }
    }

    var body: some View {
        let timeline = ComposerToolsTimeline(progress: progress, reduceMotion: reduceMotion)
        let growth = ComposerToolsMetrics.growth(barHeight: barHeight, layout: .double)
        Color.clear
            .floatingSurface(in: .rect(cornerRadius: ComposerToolsMetrics.cardCornerRadius, style: .continuous))
            .padding(.top, -timeline.expansion * growth)
    }
}

/// 输入行上方的文本工具。作为 overlay 挂在控件行顶边，底边固定，不参与控件行的布局。
struct ComposerToolsLayer<Tools: View>: View, Animatable {
    var progress: Double
    var barHeight: CGFloat
    let isOpen: Bool
    let layout: ComposerLayoutMode
    let reduceMotion: Bool
    let tools: Tools

    nonisolated var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(progress, barHeight) }
        set { (progress, barHeight) = (newValue.first, newValue.second) }
    }

    var body: some View {
        Group {
            switch layout {
            case .double:
                if isMounted { cardTools.transition(.identity) }
            case .single:
                pillTools
            }
        }
        .allowsHitTesting(isOpen)
        .accessibilityHidden(!isOpen)
    }

    /// 完全收起才卸载工具。开合途中始终是同一份，掉头时不会冒出第二份。
    private var isMounted: Bool { isOpen || progress > 0 }

    private var timeline: ComposerToolsTimeline {
        ComposerToolsTimeline(progress: progress, reduceMotion: reduceMotion)
    }

    private var cardTools: some View {
        let restingPadding = ComposerToolsMetrics.cardRestingTopPadding
        let growth = ComposerToolsMetrics.growth(barHeight: barHeight, layout: .double)
        let radius = ComposerToolsMetrics.cardCornerRadius
        return VStack(spacing: 0) {
            tools
                .padding(.horizontal, 6)
                .padding(.top, ComposerToolsMetrics.cardToolsTopPadding)
                .padding(.bottom, ComposerToolsMetrics.cardToolsBottomPadding)
            Divider()
                .frame(height: ComposerToolsMetrics.cardDividerHeight)
                .padding(.horizontal, 10)
                .padding(.bottom, ComposerToolsMetrics.cardDividerBottomPadding)
        }
        .fixedSize(horizontal: false, vertical: true)
        .opacity(timeline.toolsOpacity)
        // 与卡片顶边同一条线，工具不会露到卡片外面。
        .mask(alignment: .bottom) {
            UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous)
                .frame(height: timeline.expansion * growth + restingPadding)
        }
        .frame(height: 0, alignment: .bottom)
        .offset(y: restingPadding)
    }

    private var pillTools: some View {
        let height = barHeight + ComposerToolsMetrics.pillVerticalPadding * 2
        let shape = RoundedRectangle(cornerRadius: ComposerToolsMetrics.pillCornerRadius, style: .continuous)
        // 单行没有卡片可长，工具条自己从半高长到全高，底边不动。
        let visibleHeight = height * (0.5 + 0.5 * timeline.expansion)
        return Color.clear
            .frame(height: height)
            // 玻璃底常驻，收起时只是全透明：现挂现显的玻璃有一段系统自带的成形过程，
            // 比工具淡入慢，图标会先浮在消息上。
            .background(alignment: .bottom) {
                Color.clear
                    .floatingSurface(in: shape)
                    .frame(height: visibleHeight)
                    .opacity(min(1, timeline.progress * 2.5))
            }
            .overlay(alignment: .bottom) {
                if isMounted {
                    tools
                        .padding(.horizontal, 6)
                        .padding(.vertical, ComposerToolsMetrics.pillVerticalPadding)
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(timeline.toolsOpacity)
                        .mask(alignment: .bottom) { shape.frame(height: visibleHeight) }
                        .transition(.identity)
                }
            }
            .padding(.horizontal, 2)
            .frame(height: 0, alignment: .bottom)
            .offset(y: -ComposerToolsMetrics.pillGap)
    }
}

/// 工具展开时把回复条、提及候选等上方内容一起托高。只改绘制位置，不改布局。
struct ComposerToolsLift: ViewModifier, Animatable {
    var progress: Double
    var growth: CGFloat
    let reduceMotion: Bool

    nonisolated var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(progress, growth) }
        set { (progress, growth) = (newValue.first, newValue.second) }
    }

    func body(content: Content) -> some View {
        let timeline = ComposerToolsTimeline(progress: progress, reduceMotion: reduceMotion)
        content.offset(y: -timeline.expansion * growth)
    }
}
