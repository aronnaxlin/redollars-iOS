import SwiftUI

/// 统一表情选择面板 —— 反应 sheet 与输入框发表情共用。
///
/// 分组照抄 `refs/android` `Smilies.pickerGroups / composerGroups`（源头是 preact smilies.ts）：
/// - `.reactions`：TV / BGM / VS / 500。**Bangumi 反应只收 `bgm` 码**，大表情不可用。
/// - `.composer`：上述 + Musume / Blake 大表情（分节、插入 `(musume_XX)`/`(blake_XX)`）。
///
/// 风格按现行 iOS：胶囊 tab（表情图标 + 选中展开名字、tint 淡底），网格用
/// `RemoteImage`（进程级缓存 + GIF 动图），不再有 iOS 11 味的蓝字 tab / AsyncImage。
struct SmileyPicker: View {

    enum Mode {
        /// 反应：仅 bgm 码分组（TV/BGM/VS/500）。
        case reactions
        /// 发帖：加 Musume/Blake 大表情。
        case composer
    }

    let mode: Mode
    let onPick: (String) -> Void

    @State private var tabIndex = 0

    // MARK: 分组数据（照抄 Android Smilies.kt，勿凭猜改区间）

    struct Group {
        let name: String
        let iconCode: String
        let isLarge: Bool
        /// 小组：单节无标题；大组：多节带标题。
        let sections: [(title: String?, codes: [String])]
    }

    private static let smallGroups: [Group] = [
        Group(name: "TV", iconCode: "(bgm24)", isLarge: false,
              sections: [(nil, (24...125).map { "(bgm\($0))" })]),
        Group(name: "BGM", iconCode: "(bgm1)", isLarge: false,
              sections: [(nil, (1...23).map { "(bgm\($0))" })]),
        Group(name: "VS", iconCode: "(bgm200)", isLarge: false,
              sections: [(nil, (200...238).map { "(bgm\($0))" })]),
        Group(name: "500", iconCode: "(bgm500)", isLarge: false,
              sections: [(nil, (500...529).map { "(bgm\($0))" })]),
    ]

    /// musume 分节（`ids(start, end, extra...)` = 区间 + 追加零散 id，照抄 Android）。
    private static let musumeSections: [(String, [Int])] = [
        ("情绪反应", Array(6...42) + [100, 106, 108, 118]),
        ("动作道具", Array(43...76) + [101, 102, 103, 99, 107, 112, 109, 110, 111, 113, 114, 115, 116, 117]),
        ("日常状态", Array(77...93) + [104, 105, 94, 95, 96]),
        ("提示反馈", Array(1...5)),
    ]
    private static let blakeSections: [(String, [Int])] = [
        musumeSections[0],
        musumeSections[1],
        ("得分反馈", [97, 98]),
        musumeSections[2],
        musumeSections[3],
    ]

    private static func largeGroup(name: String, prefix: String, sections: [(String, [Int])]) -> Group {
        Group(
            name: name,
            iconCode: "(\(prefix)03)",
            isLarge: true,
            sections: sections.map { title, ids in
                (title, ids.map { "(\(prefix)\(String(format: "%02d", $0)))" })
            })
    }

    private static let composerGroups: [Group] = smallGroups + [
        largeGroup(name: "Musume", prefix: "musume_", sections: musumeSections),
        largeGroup(name: "Blake", prefix: "blake_", sections: blakeSections),
    ]

    private var groups: [Group] {
        mode == .composer ? Self.composerGroups : Self.smallGroups
    }

    // MARK: - UI

    var body: some View {
        VStack(spacing: 8) {
            tabBar
            gridArea
        }
    }

    /// 胶囊 tab 行：图标恒显，选中展开组名 + tint 淡底。
    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    let selected = index == tabIndex
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { tabIndex = index }
                    } label: {
                        HStack(spacing: 4) {
                            SmileyImage(code: group.iconCode)
                                .frame(width: 22, height: 22)
                            if selected {
                                Text(group.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.tint)
                                    .transition(.blurReplace)
                                    .fixedSize()
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        // ⚠️ 背景只能是**纯填充**（材质/色），不能用 glassEffect ——
                        // 一排多个 glassEffect 无 GlassEffectContainer 时会拦截点击，
                        // 真机实测 tab 点不动。ultraThinMaterial 玻璃观感够、且对命中透明。
                        .background {
                            if selected {
                                Capsule().fill(.tint.opacity(0.15))
                            } else {
                                Capsule().fill(.ultraThinMaterial)
                            }
                        }
                        .contentShape(.capsule)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .padding(.horizontal, 12)
        }
    }

    @ViewBuilder
    private var gridArea: some View {
        let group = groups[min(tabIndex, groups.count - 1)]
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(group.sections.enumerated()), id: \.offset) { _, section in
                    if let title = section.title {
                        Text(title)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                    }
                    grid(codes: section.codes, isLarge: group.isLarge)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private func grid(codes: [String], isLarge: Bool) -> some View {
        let side: CGFloat = isLarge ? 58 : 34
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: side + 10), spacing: 6)],
            spacing: isLarge ? 10 : 6
        ) {
            ForEach(codes, id: \.self) { code in
                Button {
                    onPick(code)
                } label: {
                    SmileyImage(code: code)
                        .frame(width: side, height: side)
                        // 命中区放大到整格，小表情不用点得那么准。
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }
}

/// 表情图（`RemoteImage`：进程级缓存 + GIF 动图；加载前占透明位，不跳动）。
private struct SmileyImage: View {
    let code: String

    var body: some View {
        if let url = Smilies.urlFor(code) {
            RemoteImage(url: url, contentMode: .scaleAspectFit)
        } else {
            Text(code).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
