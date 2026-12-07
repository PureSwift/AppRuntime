import Foundation
import Testing
import SpriteCore
import SpriteGraph
@testable import DynamicSprite
@testable import SpriteBaking

/// The example's `pixel.fnt` is swift-sprite's own debug font, its 3×5
/// glyphs, written as a BMFont: no third-party font is in the example.
///
/// Run with `REGENERATE_PIXEL_FONT=1` to write it again.
@Suite struct PixelFontTests {

    static let sprites = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Examples/ExampleSprites/resources/Sprites")

    /// The font's description and page, from `BitmapFont.debug`.
    static func expected() throws -> (text: String, page: PixelBuffer) {
        let backend = RecordingBackend()
        let font = try BitmapFont.debug(backend: backend)
        let (page, _) = try backend.texture(font.texture.id)
        var lines = [
            #"info face="swift-sprite debug" size=\#(Int(font.size)) bold=0 italic=0 charset="" unicode=1 stretchH=100 smooth=0 aa=1 padding=0,0,0,0 spacing=1,1 outline=0"#,
            "common lineHeight=\(Int(font.lineHeight)) base=\(Int(font.baseline)) scaleW=\(page.width) scaleH=\(page.height) pages=1 packed=0",
            #"page id=0 file="pixel_0.png""#,
            "chars count=\(font.glyphs.count)",
        ]
        let glyphs = font.glyphs.map { (scalar: $0.key.unicodeScalars.first!.value, glyph: $0.value) }
        for (scalar, glyph) in glyphs.sorted(by: { $0.scalar < $1.scalar }) {
            let r = glyph.region
            lines.append("char id=\(scalar) x=\(Int(r.minX)) y=\(Int(r.minY)) width=\(Int(r.width)) height=\(Int(r.height)) "
                + "xoffset=\(Int(glyph.offset.x)) yoffset=\(Int(glyph.offset.y)) xadvance=\(Int(glyph.advance)) page=0 chnl=15")
        }
        return (lines.joined(separator: "\n") + "\n", page)
    }

    @Test func isSwiftSpritesDebugFont() throws {
        let (text, page) = try Self.expected()
        let fnt = Self.sprites.appendingPathComponent("pixel.fnt")
        let png = Self.sprites.appendingPathComponent("pixel_0.png")
        if ProcessInfo.processInfo.environment["REGENERATE_PIXEL_FONT"] == "1" {
            try Data(text.utf8).write(to: fnt)
            try Data(CompressedPNG.encode(page)).write(to: png)
        }
        #expect(try String(contentsOf: fnt, encoding: .utf8) == text)
        #expect(try PNGImage.decode([UInt8](Data(contentsOf: png))) == page)
    }
}
