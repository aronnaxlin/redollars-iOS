import SwiftUI

/// 完整表情选择器 —— TV/BGM/VS/500 标签页网格。
///
/// 对照 preact `ReactionPickerFloating`：标签页切换分组，网格展示表情，
/// 点击即选。不含 BMO/收藏（那些是发帖用的，不是反应）。
struct ReactionPickerSheet: View {
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activeTab = 0

    private static let tabs = ["TV", "BGM", "VS", "500"]

    var body: some View {
        VStack(spacing: 0) {
            // 标签页
            HStack(spacing: 0) {
                ForEach(Array(Self.tabs.enumerated()), id: \.offset) { index, name in
                    Button {
                        activeTab = index
                    } label: {
                        Text(name)
                            .font(.subheadline.weight(activeTab == index ? .semibold : .regular))
                            .foregroundStyle(activeTab == index ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                }
            }
            .background(.bar)

            Divider()

            // 表情网格
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 8) {
                    ForEach(codes(for: activeTab), id: \.self) { code in
                        Button {
                            onPick(code)
                        } label: {
                            if let url = Smilies.urlFor(code) {
                                AsyncImage(url: url) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().scaledToFit()
                                    default:
                                        Color.clear
                                    }
                                }
                                .frame(width: 32, height: 32)
                            } else {
                                Text(code).font(.caption2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
        }
    }

    /// 生成指定标签页的表情代码列表（对照 preact `generateSmileyCodes`）。
    private func codes(for tab: Int) -> [String] {
        switch tab {
        case 0: // TV: 24-125 → (bgm24)...(bgm125)
            return (24...125).map { "(bgm\($0))" }
        case 1: // BGM: 1-23 → (bgm1)...(bgm23)
            return (1...23).map { "(bgm\($0))" }
        case 2: // VS: 200-238 → (bgm200)...(bgm238)
            return (200...238).map { "(bgm\($0))" }
        case 3: // 500: 500-529 → (bgm500)...(bgm529)
            return (500...529).map { "(bgm\($0))" }
        default:
            return []
        }
    }
}
