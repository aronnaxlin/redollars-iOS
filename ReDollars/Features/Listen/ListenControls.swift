// MarqueeText and ListenProgress are adapted from AppleMusicStylePlayer (MarqueeText.swift, ElasticSlider.swift)
// via MusicGo. Copyright (c) 2025 Alexey Vorobyov, MIT License; full text in NOTICE.md beside this file.

import SwiftUI

struct MarqueeText: View {
    let text: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var viewWidth: CGFloat = 0
    @State private var isMoving = false

    private static let fade: CGFloat = 24
    private static let spacing: CGFloat = 60

    init(_ text: String) {
        self.text = text
    }

    private var overflows: Bool { textWidth > viewWidth && viewWidth > 0 }

    var body: some View {
        Text(text)
            .lineLimit(1)
            .opacity(overflows && !reduceMotion ? 0 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewWidth = $0 }
            .background {
                Text(text).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if overflows, !reduceMotion { moving }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
            .id(text)
    }

    private var moving: some View {
        HStack(spacing: Self.spacing) {
            Text(text).fixedSize()
            Text(text).fixedSize()
        }
        .offset(x: isMoving ? -(textWidth + Self.spacing) : 0)
        .frame(width: viewWidth, alignment: .leading)
        .mask {
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: Self.fade)
            }
        }
        .onAppear {
            withAnimation(.linear(duration: textWidth / 30).delay(2).repeatForever(autoreverses: false)) {
                isMoving = true
            }
        }
    }
}

/// Read-only: the room has no shared seek.
struct ListenProgress: View {
    let position: TimeInterval
    let duration: TimeInterval?

    private var fraction: Double {
        guard let duration, duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { proxy in
                Capsule()
                    .fill(.white.opacity(0.25))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.75)).frame(width: proxy.size.width * fraction)
                    }
                    .clipShape(.capsule)
            }
            .frame(height: 6)
            HStack {
                Text(Self.format(position))
                Spacer()
                Text(duration.map { "-" + Self.format(max(0, $0 - position)) } ?? "--:--")
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Self.format(position))，共 \(duration.map(Self.format) ?? "未知")")
    }

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        let minutes = total / 60 % 60, secs = total % 60
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

struct ListenButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 60, height: 60)
            .background(.white.opacity(configuration.isPressed ? 0.2 : 0), in: .circle)
            .contentShape(.circle)
            .scaleEffect(configuration.isPressed ? 0.85 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(.smooth(duration: 0.2), value: configuration.isPressed)
    }
}
