import SwiftUI

/// 按下即时反馈的按钮样式。
///
/// `.buttonStyle(.plain)` **没有任何按下态**（不缩放、不变淡）——用户实测「缺乏反馈、不跟手」。
/// iOS 26 的 Liquid Glass 按钮靠 `.interactive()` 自带触摸反馈；但套 `.plain` 的地方
/// （长按菜单行、反应芯片、快捷表情）没有，全靠这个补上：按下轻微缩放 + 变淡，弹性回弹。
struct PressableButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94
    var pressedOpacity: CGFloat = 0.6

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? pressedOpacity : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// 整行高亮 + 轻缩放的按下态（用于长按菜单的操作行）。
struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.08) : .clear)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
