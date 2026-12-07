import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import ReDollars

@Suite("Viewport-safe apply")
struct ViewportApplyTests {

    private func item(_ id: Int64, text: String = "x") -> MessageGrouping.Item {
        let message = MessageDTO(
            id: FlexInt64(id), dbId: FlexInt64(id), uid: FlexInt64(1), message: text,
            timestamp: FlexInt64(1_784_500_000 + id * 60, wasString: true),
            bangumiId: nil, nickname: "u", avatar: nil, color: nil, isHTML: nil, kind: "text",
            replyToID: nil, isDeleted: nil, editedAt: nil, originalContent: nil, replyDetails: nil,
            reactions: nil, tempID: nil, imageMeta: nil)
        return MessageGrouping.Item(id: String(id), kind: .message(message),
                                    isGroupStart: true, isGroupEnd: true, isOutgoing: false)
    }

    private func applied(_ items: [MessageGrouping.Item]) -> ([String], [String: MessageGrouping.Item]) {
        (items.map(\.id), Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }))
    }

    @Test func olderPagePrependedIsSafe() {
        let current = (10...20).map { item($0) }
        let (ids, lookup) = applied(current)
        let next = (1...9).map { item($0) } + current
        #expect(MessageList.Coordinator.changesOnlyBeforeRow(5, appliedIDs: ids, applied: lookup, newItems: next))
    }

    @Test func newMessageAtBottomIsNotSafe() {
        let current = (10...20).map { item($0) }
        let (ids, lookup) = applied(current)
        #expect(!MessageList.Coordinator.changesOnlyBeforeRow(5, appliedIDs: ids, applied: lookup,
                                                              newItems: current + [item(21)]))
    }

    @Test func editInsideViewportIsNotSafe() {
        let current = (10...20).map { item($0) }
        let (ids, lookup) = applied(current)
        var next = current
        next[next.count - 3] = item(18, text: "edited")
        #expect(!MessageList.Coordinator.changesOnlyBeforeRow(5, appliedIDs: ids, applied: lookup, newItems: next))
    }

    @Test func editAboveViewportIsSafe() {
        let current = (10...20).map { item($0) }
        let (ids, lookup) = applied(current)
        var next = current
        next[0] = item(10, text: "edited")
        #expect(MessageList.Coordinator.changesOnlyBeforeRow(5, appliedIDs: ids, applied: lookup, newItems: next))
    }
}

@Suite("Image decoding")
struct ImageDecodeTests {

    private func encoded(width: Int, height: Int, orientation: Int = 1) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(image.cgImage),
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    @Test func downsamplesButKeepsNaturalSize() throws {
        let image = try #require(ImageLoader.decode(try encoded(width: 3000, height: 2000)))
        #expect(max(image.size.width, image.size.height) <= ImageLoader.displayMaxPixel)
        #expect(image.naturalPixelSize == CGSize(width: 3000, height: 2000))
    }

    @Test func naturalSizeAppliesExifRotation() throws {
        let image = try #require(ImageLoader.decode(try encoded(width: 3000, height: 2000, orientation: 6)))
        #expect(image.naturalPixelSize == CGSize(width: 2000, height: 3000))
        #expect(image.size.height > image.size.width)
    }

    @Test func doesNotUpscaleSmallImages() throws {
        let image = try #require(ImageLoader.decode(try encoded(width: 120, height: 80)))
        #expect(image.size == CGSize(width: 120, height: 80))
    }
}

@Suite("Backend token-login")
struct TokenLoginParsingTests {

    @Test func acceptsIssuedToken() throws {
        let body = #"{"status":true,"token":"ab12","user":{"id":1}}"#
        #expect(try RymkAuth.parseTokenLogin(Data(body.utf8)) == "ab12")
    }

    @Test func rejectsFailedOrEmpty() throws {
        #expect(try RymkAuth.parseTokenLogin(Data(#"{"status":false,"message":"Invalid"}"#.utf8)) == nil)
        #expect(try RymkAuth.parseTokenLogin(Data(#"{"status":true,"token":""}"#.utf8)) == nil)
    }
}
