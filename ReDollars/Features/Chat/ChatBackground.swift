import SwiftUI
import UIKit

enum ChatBackgroundMode: String, CaseIterable, Identifiable {
    case transparent
    case lines
    case tint

    static let storageKey = "chat.backgroundMode"
    static let defaultMode: ChatBackgroundMode = .tint

    var id: Self { self }

    var title: String {
        switch self {
        case .transparent: "透明"
        case .lines: "线条"
        case .tint: "色调"
        }
    }

    func recipe(for scheme: ColorScheme, primary: RGBColor = .bangumiPrimary) -> ChatBackgroundRecipe {
        switch self {
        case .transparent:
            .none
        case .tint:
            .tint(
                stops: [
                    primary.mixed(with: RGBColor(hex: 0xA0C4FF), amount: 0.5),
                    primary.mixed(with: .white, amount: 0.5),
                    primary.mixed(with: RGBColor(hex: 0xFFC6FF), amount: 0.5),
                ],
                opacity: scheme == .dark ? 0.3 : 0.65
            )
        case .lines:
            .lines(
                wash: primary.mixed(with: .white, amount: 0.94),
                washOpacity: scheme == .dark ? 0 : 0.2,
                stroke: primary.mixed(with: .white, amount: 0.7),
                strokeOpacity: scheme == .dark ? 0.1 : 0.7
            )
        }
    }
}

enum ChatBackgroundRecipe: Equatable {
    case none
    case tint(stops: [RGBColor], opacity: Double)
    case lines(wash: RGBColor, washOpacity: Double, stroke: RGBColor, strokeOpacity: Double)

    static let gradientDegrees: Double = 160
}

struct RGBColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double

    static let white = RGBColor(hex: 0xFFFFFF)
    static let bangumiPrimary = RGBColor(hex: 0xF09199)

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    func mixed(with other: RGBColor, amount: Double) -> RGBColor {
        RGBColor(
            red: red + (other.red - red) * amount,
            green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount
        )
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
}

/// Bubble fills from the web client's `.chat-message .bubble` rules, so bubbles stay opaque over the background.
enum ChatBubblePalette {
    static let incomingLight = RGBColor.white
    static let incomingDark = RGBColor(hex: 0x212121)

    static func outgoingLight(primary: RGBColor = .bangumiPrimary) -> RGBColor {
        primary.mixed(with: .white, amount: 0.8)
    }
    static func outgoingDark(primary: RGBColor = .bangumiPrimary) -> RGBColor {
        primary.mixed(with: RGBColor(hex: 0x180518), amount: 0.6)
    }

    static let incoming = UIColor { $0.userInterfaceStyle == .dark ? incomingDark.uiColor : incomingLight.uiColor }
    static let outgoing = UIColor {
        $0.userInterfaceStyle == .dark ? outgoingDark().uiColor : outgoingLight().uiColor
    }
    static let shadow = RGBColor(hex: 0x10232F).uiColor
    static let shadowOpacity: Float = 0.15
}

enum CSSBackgroundGeometry {
    static func linearGradientEndpoints(degrees: Double, in size: CGSize) -> (start: CGPoint, end: CGPoint) {
        let radians = degrees * .pi / 180
        let dx = sin(radians)
        let dy = -cos(radians)
        let half = (abs(size.width * dx) + abs(size.height * dy)) / 2
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return (
            CGPoint(x: center.x - dx * half, y: center.y - dy * half),
            CGPoint(x: center.x + dx * half, y: center.y + dy * half)
        )
    }

    static func tileOrigins(tile: CGSize, in size: CGSize, centered: Bool) -> [CGPoint] {
        guard tile.width > 0, tile.height > 0, size.width > 0, size.height > 0 else { return [] }
        let startX = centered ? leadingOffset((size.width - tile.width) / 2, step: tile.width) : 0
        let startY = centered ? leadingOffset((size.height - tile.height) / 2, step: tile.height) : 0
        return stride(from: startY, to: size.height, by: tile.height).flatMap { originY in
            stride(from: startX, to: size.width, by: tile.width).map { originX in CGPoint(x: originX, y: originY) }
        }
    }

    private static func leadingOffset(_ value: CGFloat, step: CGFloat) -> CGFloat {
        let remainder = value.truncatingRemainder(dividingBy: step)
        return remainder > 0 ? remainder - step : remainder
    }
}

enum ChatBackgroundPattern {
    static let tileWidth: CGFloat = 400

    @MainActor static let image: UIImage? = Bundle.main
        .path(forResource: "ChatBackgroundPattern", ofType: "png")
        .flatMap(UIImage.init(contentsOfFile:))

    static func tileSize(for imageSize: CGSize) -> CGSize {
        guard imageSize.width > 0 else { return .zero }
        return CGSize(width: tileWidth, height: tileWidth * imageSize.height / imageSize.width)
    }
}

struct ChatBackgroundView: View {
    @AppStorage(ChatBackgroundMode.storageKey) private var mode = ChatBackgroundMode.defaultMode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        layers(mode.recipe(for: colorScheme))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func layers(_ recipe: ChatBackgroundRecipe) -> some View {
        switch recipe {
        case .none:
            Color.clear
        case let .tint(stops, opacity):
            let pattern = ChatBackgroundPattern.image
            Canvas { context, size in
                let ends = CSSBackgroundGeometry.linearGradientEndpoints(
                    degrees: ChatBackgroundRecipe.gradientDegrees, in: size)
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .linearGradient(
                        Gradient(colors: stops.map(\.color)), startPoint: ends.start, endPoint: ends.end)
                )
                context.blendMode = .overlay
                Self.drawPattern(pattern, in: &context, size: size, centered: true)
            }
            .opacity(opacity)
        case let .lines(wash, washOpacity, stroke, strokeOpacity):
            let pattern = ChatBackgroundPattern.image
            ZStack {
                wash.color.opacity(washOpacity)
                Canvas { context, size in
                    Self.drawPattern(pattern, in: &context, size: size, centered: false)
                    context.blendMode = .sourceIn
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(stroke.color))
                }
                .opacity(strokeOpacity)
            }
        }
    }

    private static func drawPattern(
        _ pattern: UIImage?, in context: inout GraphicsContext, size: CGSize, centered: Bool
    ) {
        guard let pattern else { return }
        let tile = ChatBackgroundPattern.tileSize(for: pattern.size)
        let resolved = context.resolve(Image(uiImage: pattern))
        for origin in CSSBackgroundGeometry.tileOrigins(tile: tile, in: size, centered: centered) {
            context.draw(resolved, in: CGRect(origin: origin, size: tile))
        }
    }
}
