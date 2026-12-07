import CoreGraphics
import SwiftUI
import Testing
@testable import ReDollars

@Suite("聊天背景")
struct ChatBackgroundTests {

    private func matches(_ color: RGBColor, _ expected: [Double]) -> Bool {
        zip([color.red, color.green, color.blue], expected).allSatisfy { abs($0 * 255 - $1) < 0.001 }
    }

    private func isClose(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        abs(lhs.x - rhs.x) < 0.001 && abs(lhs.y - rhs.y) < 0.001
    }

    @Test func modesMatchWebSettingsPanelOrderAndDefault() {
        #expect(ChatBackgroundMode.allCases.map(\.rawValue) == ["transparent", "lines", "tint"])
        #expect(ChatBackgroundMode.allCases.map(\.title) == ["透明", "线条", "色调"])
        #expect(ChatBackgroundMode.defaultMode == .tint)
    }

    @Test func bubblesMatchWebColorMix() {
        #expect(matches(ChatBubblePalette.outgoingLight(), [252, 233, 234.6]))
        #expect(matches(ChatBubblePalette.outgoingDark(), [110.4, 61, 75.6]))
        #expect(matches(ChatBubblePalette.incomingLight, [255, 255, 255]))
        #expect(matches(ChatBubblePalette.incomingDark, [33, 33, 33]))
    }

    @Test func transparentDrawsNothing() {
        #expect(ChatBackgroundMode.transparent.recipe(for: .light) == .none)
        #expect(ChatBackgroundMode.transparent.recipe(for: .dark) == .none)
    }

    @Test func tintMixesPrimaryIntoThreeStopsAndFadesInDarkMode() throws {
        guard case let .tint(stops, opacity) = ChatBackgroundMode.tint.recipe(for: .light) else {
            Issue.record("expected tint")
            return
        }
        #expect(stops.count == 3)
        #expect(matches(stops[0], [200, 170.5, 204]))
        #expect(matches(stops[1], [247.5, 200, 204]))
        #expect(matches(stops[2], [247.5, 171.5, 204]))
        #expect(opacity == 0.65)

        guard case let .tint(darkStops, darkOpacity) = ChatBackgroundMode.tint.recipe(for: .dark) else {
            Issue.record("expected tint")
            return
        }
        #expect(darkStops == stops)
        #expect(darkOpacity == 0.3)
    }

    @Test func linesUseFaintWashAndTintedStrokes() {
        guard case let .lines(wash, washOpacity, stroke, strokeOpacity) = ChatBackgroundMode.lines.recipe(for: .light)
        else {
            Issue.record("expected lines")
            return
        }
        #expect(matches(wash, [254.1, 248.4, 248.88]))
        #expect(washOpacity == 0.2)
        #expect(matches(stroke, [250.5, 222, 224.4]))
        #expect(strokeOpacity == 0.7)

        guard case let .lines(_, darkWashOpacity, darkStroke, darkStrokeOpacity) =
            ChatBackgroundMode.lines.recipe(for: .dark)
        else {
            Issue.record("expected lines")
            return
        }
        #expect(darkWashOpacity == 0)
        #expect(darkStroke == stroke)
        #expect(darkStrokeOpacity == 0.1)
    }

    @Test func gradientLineFollowsCSSAngleConvention() {
        let size = CGSize(width: 100, height: 200)
        let toBottom = CSSBackgroundGeometry.linearGradientEndpoints(degrees: 180, in: size)
        #expect(isClose(toBottom.start, CGPoint(x: 50, y: 0)))
        #expect(isClose(toBottom.end, CGPoint(x: 50, y: 200)))

        let toRight = CSSBackgroundGeometry.linearGradientEndpoints(degrees: 90, in: size)
        #expect(isClose(toRight.start, CGPoint(x: 0, y: 100)))
        #expect(isClose(toRight.end, CGPoint(x: 100, y: 100)))

        let tilted = CSSBackgroundGeometry.linearGradientEndpoints(degrees: 160, in: size)
        #expect(tilted.end.x > tilted.start.x)
        #expect(tilted.end.y > tilted.start.y)
        let length = hypot(tilted.end.x - tilted.start.x, tilted.end.y - tilted.start.y)
        let radians = 160 * Double.pi / 180
        #expect(abs(length - (abs(100 * sin(radians)) + abs(200 * cos(radians)))) < 0.001)
    }

    @Test func centeredTilesPutOneTileInTheMiddle() {
        let tile = CGSize(width: 400, height: 800)
        let origins = CSSBackgroundGeometry.tileOrigins(tile: tile, in: CGSize(width: 390, height: 844), centered: true)
        #expect(origins == [CGPoint(x: -5, y: -778), CGPoint(x: -5, y: 22), CGPoint(x: -5, y: 822)])
    }

    @Test func maskTilesStartAtTopLeading() {
        let tile = CGSize(width: 400, height: 800)
        let origins = CSSBackgroundGeometry.tileOrigins(
            tile: tile, in: CGSize(width: 820, height: 900), centered: false)
        #expect(origins == [
            CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 0), CGPoint(x: 800, y: 0),
            CGPoint(x: 0, y: 800), CGPoint(x: 400, y: 800), CGPoint(x: 800, y: 800),
        ])
        #expect(CSSBackgroundGeometry.tileOrigins(tile: tile, in: .zero, centered: true).isEmpty)
    }

    @MainActor
    @Test func bundledPatternTilesAt400PointsWide() throws {
        let image = try #require(ChatBackgroundPattern.image)
        let tile = ChatBackgroundPattern.tileSize(for: image.size)
        #expect(tile.width == 400)
        #expect(abs(tile.height - 400 * 2312.5 / 1125) < 1)
    }
}
