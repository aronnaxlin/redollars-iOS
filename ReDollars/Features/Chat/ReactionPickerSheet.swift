import SwiftUI

/// 「更多表情」反应选择 sheet —— `SmileyPicker` 的薄封装。
///
/// ⚠️ **反应只收 `bgm` 码**（TV/BGM/VS/500），Musume/Blake 大表情只有发帖能用
///（`.composer` 模式），这里必须是 `.reactions`。样式已随 SmileyPicker 现代化
///（胶囊 tab + RemoteImage 动图），不再有旧的蓝字 tab。
struct ReactionPickerSheet: View {
    let onPick: (String) -> Void

    var body: some View {
        SmileyPicker(mode: .reactions, onPick: onPick)
            .padding(.top, 14)
    }
}
