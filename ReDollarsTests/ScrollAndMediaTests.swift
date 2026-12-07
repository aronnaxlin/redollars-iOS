import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import ReDollars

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
