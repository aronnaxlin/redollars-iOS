import SwiftUI
import UIKit

/// The current cover and the 3×3 colours sampled from it for the room background. Adapted from MusicGo.
@MainActor @Observable
final class ListenArtwork {
    private(set) var image: UIImage?
    private(set) var colors = ListenArtwork.fallback

    static let fallback: [Color] = (0..<9).map {
        Color(hue: 0.95 + Double($0 % 3) * 0.02, saturation: 0.35, brightness: 0.22 + Double($0 / 3) * 0.05)
    }

    func load(_ url: URL?) async {
        var loaded: UIImage?
        if let url { loaded = await Self.fetch(url) }
        guard !Task.isCancelled else { return }
        withAnimation(.smooth(duration: 0.6)) {
            image = loaded
            colors = loaded.flatMap(Self.colors) ?? Self.fallback
        }
    }

    private static func fetch(_ url: URL) async -> UIImage? {
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(attempt * 2)) }
            guard !Task.isCancelled else { return nil }
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { continue }
            guard let image = UIImage(data: data) else { return nil }
            let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            let ratio = min(1, 1000 / max(pixels.width, pixels.height, 1))
            return await image.byPreparingThumbnail(
                ofSize: CGSize(width: pixels.width * ratio, height: pixels.height * ratio)) ?? image
        }
        return nil
    }

    private static func colors(of image: UIImage) -> [Color]? {
        let side = 30
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cgImage = image.cgImage,
              let context = CGContext(
                data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        let cell = side / 3
        return (0..<9).map { index in
            var sum = [0.0, 0.0, 0.0]
            for row in 0..<cell {
                for column in 0..<cell {
                    let offset = ((index / 3 * cell + row) * side + index % 3 * cell + column) * 4
                    for channel in 0..<3 { sum[channel] += Double(pixels[offset + channel]) }
                }
            }
            let average = sum.map { $0 / (255 * Double(cell * cell)) }
            let gray = 0.21 * average[0] + 0.72 * average[1] + 0.07 * average[2]
            let vivid = average.map { min(1, max(0, gray + ($0 - gray) * 1.3)) * 0.65 }
            return Color(red: vivid[0], green: vivid[1], blue: vivid[2])
        }
    }
}

struct ListenArtworkBackground: View {
    let colors: [Color]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDrifting = false

    var body: some View {
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], isDrifting ? [0.7, 0.35] : [0.3, 0.65], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: colors
        )
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) { isDrifting = true }
        }
    }
}

struct ListenArtworkImage: View {
    let image: UIImage?
    let cornerRadius: CGFloat

    var body: some View {
        Color.white.opacity(0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    GeometryReader { proxy in
                        Image(systemName: "music.note")
                            .font(.system(size: proxy.size.width * 0.35))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct ListenCover: View {
    let url: URL?

    var body: some View {
        Color.white.opacity(0.12)
            .overlay {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "music.note").foregroundStyle(.white.opacity(0.5))
                }
            }
            .clipShape(.rect(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}
