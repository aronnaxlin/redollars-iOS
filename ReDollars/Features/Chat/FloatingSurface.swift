import SwiftUI

/// 浮动控件的表面材质。
///
/// ⚠️ **只贴在元素本身，不要做成整条栏。**
/// iMessage 的标题药丸与输入胶囊都是**悬浮元素**，背后就是聊天背景，
/// 内容直接从元素后面滚过去 —— 不存在一条覆盖整宽的模糊挡板。
/// 早期实现给容器加了 `.ultraThinMaterial`，等于凭空造出一块灰色统治区，观感完全不对。
///
/// iOS 26+ 走 Liquid Glass；更早版本退回系统材质，保持功能与观感可用。
/// 按 `skills/swiftui-liquid-glass`：`.glassEffect()` 必须在**布局与外观修饰之后**应用。
extension View {

    /// 悬浮控件表面。`interactive` 用于可点击元素（Liquid Glass 会响应触摸）。
    @ViewBuilder
    func floatingSurface(in shape: some Shape, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }
}

/// 把相邻的浮动控件包进同一个 glass 容器，让它们共享渲染与融合。
/// 按 skill 要求：**一组相关效果用一个 `GlassEffectContainer`**，不要嵌套。
struct FloatingGroup<Content: View>: View {

    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {

    /// 让滚动内容在上下边缘柔化，配合浮动的标题药丸与输入胶囊。
    /// iOS 26+ 用系统的 scroll edge effect；更早版本无此机制，直接跳过
    /// （退化为内容贴边，功能不受影响）。
    @ViewBuilder
    func softScrollEdges() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
    }
}
