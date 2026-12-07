import SwiftUI

/// 「更多表情」反应选择 sheet。反应只收 `bgm` 码（TV/BGM/VS/500），所以用 `.reactions` 模式。
struct ReactionPickerSheet: View {
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SmileyPicker(mode: .reactions, onPick: onPick)
                .padding(.top, 8)
                .navigationTitle("贴表情")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                }
        }
    }
}
