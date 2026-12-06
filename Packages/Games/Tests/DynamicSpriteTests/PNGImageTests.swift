import Foundation
import Testing
import SpriteCore
import SpriteFormats
@testable import DynamicSprite

/// The guest's PNG decoder against swift-sprite's fixtures and its host
/// decoder.
@Suite struct PNGImageTests {

    static func fixture(_ name: String) throws -> [UInt8] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/PNG/\(name)", withExtension: nil))
        return try [UInt8](Data(contentsOf: url))
    }

    @Test(arguments: ["rgba8", "palette2-trns", "graya8-interlaced", "rgb16-trns", "generic-rgb"])
    func decodesAsTheHostDoes(_ name: String) throws {
        let png = try Self.fixture("\(name).png")
        let image = try PNGImage.decode(png)
        // The expected straight-alpha RGBA. The tagged image holds
        // ColorSync's conversion to sRGB, which ours matches within a step.
        let expected = try Self.fixture("\(name).rgba")
        #expect(image.pixels.count == expected.count)
        let largest = zip(image.pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(largest <= (name == "generic-rgb" ? 1 : 0))
        #expect(image == (try PixelBuffer(png: png)))
    }

    @Test func rejectsWhatIsNotAPNG() {
        #expect(throws: PNGImage.Error.invalidSignature) { try PNGImage.decode([]) }
        #expect(throws: PNGImage.Error.invalidSignature) { try PNGImage.decode(Array("GIF89a and more".utf8)) }
    }

    @Test func reportsATruncatedFile() throws {
        let png = try Self.fixture("rgba8.png")
        #expect(throws: PNGImage.Error.truncated) { try PNGImage.decode(Array(png.prefix(png.count / 2))) }
    }

    @Test func reportsGarbledData() throws {
        var png = try Self.fixture("rgba8.png")
        // Past the signature and IHDR, into the image data.
        for index in 40 ..< png.count - 12 {
            png[index] ^= 0x5A
        }
        #expect(throws: (any Error).self) { try PNGImage.decode(png) }
    }
}
