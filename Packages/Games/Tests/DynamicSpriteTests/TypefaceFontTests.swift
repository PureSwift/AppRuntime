import Testing
import DynamicFonts
import RuntimeNative
import SpriteCore
import SpriteGLSL
import SpriteGraph
@testable import DynamicSprite

/// A host font: every character is a glyph numbered by its scalar, 3×4
/// pixels of coverage equal to its number's low byte, except a space,
/// which is empty. "€" comes from a fallback face, and "😀" is a color
/// glyph there. "fi" shapes as one ligature glyph unless `-liga` is asked.
final class StandInFontFace: FontFace {

    nonisolated(unsafe) static var calls: [String] = []

    nonisolated(unsafe) static var lastNumber: Int32 = 0

    let number: Int32

    var fallback: StandInFontFace?

    init() {
        StandInFontFace.lastNumber += 1
        number = StandInFontFace.lastNumber
    }

    static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> StandInFontFace? {
        StandInFontFace()
    }

    static func registeredNames() -> String { "" }

    func identifier() -> Int32 { number }

    func metrics() -> [UInt8] {
        FontRecords.encode(FontMetrics(ascent: 10, descent: 3, lineGap: 1, capHeight: 7, xHeight: 5, unitsPerEm: 1000))
    }

    func glyphs(_ characters: String) -> [UInt8] {
        FontRecords.encode(characters.unicodeScalars.map { Glyph($0.value) })
    }

    func shape(_ line: String, features: String) -> [UInt8] {
        StandInFontFace.calls.append("shape \(line) \(features)")
        var glyphs: [ShapedGlyph] = []
        let scalars = Array(line.unicodeScalars)
        var offset = 0, index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "f", index + 1 < scalars.count, scalars[index + 1] == "i", !features.contains("-liga") {
                glyphs.append(ShapedGlyph(glyph: Glyph(0xFB01), face: number, advance: 7, cluster: offset))
                offset += 2
                index += 2
                continue
            }
            if scalar == "€" || scalar == "😀" {
                let fallback = self.fallback ?? StandInFontFace()
                self.fallback = fallback
                glyphs.append(ShapedGlyph(glyph: Glyph(scalar.value), face: fallback.number, advance: 9,
                                          offsetY: 1, cluster: offset))
            } else {
                glyphs.append(ShapedGlyph(glyph: Glyph(scalar.value), face: number, advance: 5, cluster: offset))
            }
            offset += String(scalar).utf8.count
            index += 1
        }
        return FontRecords.encode(glyphs)
    }

    func fallback(_ identifier: Int32) -> FontFace? {
        fallback?.number == identifier ? fallback : nil
    }

    func rasterize(_ glyphs: [UInt8]) -> [UInt8] {
        let glyphs = (try? FontRecords.decodeGlyphs(glyphs)) ?? []
        StandInFontFace.calls.append("rasterize \(number) \(glyphs.count)")
        return FontRecords.encode(glyphs.map { glyph in
            if glyph.index == 0x20 { return .empty }
            if glyph.index == 0x1F600 {
                // Half-transparent premultiplied red.
                return GlyphImage(width: 1, height: 1, bearingX: 0, bearingY: 8, isColor: true, pixels: [128, 0, 0, 128])
            }
            return GlyphImage(width: 3, height: 4, bearingX: 1, bearingY: 8,
                              pixels: [UInt8](repeating: UInt8(truncatingIfNeeded: glyph.index), count: 12))
        })
    }

    func outline(_ glyph: Int32) -> [UInt8] { [] }
}

@Suite(.serialized) struct TypefaceFontTests {

    func typeface(scale: Float = 2) throws -> Typeface {
        FontFaceProxy.register(StandInFontFace.self, in: NativeRuntime.shared)
        StandInFontFace.calls = []
        return try #require(Typeface.system(size: 12, scale: scale))
    }

    func atlas(of font: BitmapFont) throws -> TypefaceAtlas {
        try #require(font.shaper as? TypefaceShaper).atlas
    }

    @Test func metricsAreInPixels() throws {
        let face = try typeface(scale: 2)
        let font = BitmapFont.typeface(face, atlasSize: 256, store: TextureStore())
        #expect(font.size == 24)
        #expect(font.lineHeight == 28)
        #expect(font.baseline == 20)
        #expect(font.descent == 6)
        #expect(font.distanceFieldSmoothing == nil)
    }

    @Test func startsWithASCIIAndLatin1InOneCall() throws {
        let face = try typeface()
        let store = TextureStore()
        let font = BitmapFont.typeface(face, atlasSize: 256, store: store)
        #expect(StandInFontFace.calls.count == 2)
        #expect(StandInFontFace.calls[0].hasSuffix(" -liga,-kern"))
        #expect(StandInFontFace.calls[1] == "rasterize \(face.identifier) \(TypefaceAtlas.defaultCharacters.unicodeScalars.count)")
        #expect(font.glyphs.count == TypefaceAtlas.defaultCharacters.count)

        let a = try #require(font.glyphs["A"])
        #expect(a.region.size == Vector2(3, 4))
        #expect(a.advance == 10)
        // Bearing 1 right, top 8 up from a 20-pixel ascent.
        #expect(a.offset == Vector2(1, 12))
        #expect(font.glyphs[" "]?.region.isEmpty == true)
        #expect(font.glyphs["f"] != nil && font.glyphs["i"] != nil)

        // Coverage in alpha, over white, as uploaded.
        let image = try atlas(of: font).image
        let x = Int(a.region.origin.x), y = Int(a.region.origin.y)
        let pixel = (y * image.width + x) * 4
        #expect(Array(image.pixels[pixel ..< pixel + 4]) == [255, 255, 255, 0x41])
        #expect(store.entries[font.texture.id]?.pixels == SpriteShaderSource.shaderPixels(image))
    }

    @Test func shapesALineOnceAndPlacesItInPixels() throws {
        let face = try typeface()
        let font = BitmapFont.typeface(face, atlasSize: 256, store: TextureStore())
        let shaper = try #require(font.shaper)
        StandInFontFace.calls = []

        let line = shaper.shape("fi A")
        #expect(line.count == 3)
        #expect(line.map(\.advance) == [14, 10, 10])
        #expect(line[2].glyph.region == font.glyphs["A"]?.region)
        #expect(shaper.shape("fi A") == line)
        // The ligature is new: one rasterize, for it alone.
        #expect(StandInFontFace.calls.filter { $0.hasPrefix("shape") } == ["shape fi A "])
        #expect(StandInFontFace.calls.filter { $0.hasPrefix("rasterize") } == ["rasterize \(face.identifier) 1"])
        #expect(try atlas(of: font).shapeCount == 1)
    }

    @Test func addsGlyphsFromFallbacksAndUploadsAgain() throws {
        let face = try typeface()
        let store = TextureStore()
        let font = BitmapFont.typeface(face, atlasSize: 256, store: store)
        let version = store.entries[font.texture.id]?.version
        let shaper = try #require(font.shaper)

        let line = shaper.shape("A€😀")
        #expect(store.entries[font.texture.id]!.version == version! + 1)
        let euro = line[1], smile = line[2]
        #expect(euro.glyph.region.size == Vector2(3, 4))
        #expect(euro.advance == 18)
        // One up, in points, is two down, in pixels.
        #expect(euro.offset == Vector2(0, -2))
        #expect(StandInFontFace.calls.last?.hasSuffix(" 2") == true)

        // A color glyph is kept straight.
        let image = try atlas(of: font).image
        let pixel = (Int(smile.glyph.region.origin.y) * image.width + Int(smile.glyph.region.origin.x)) * 4
        #expect(Array(image.pixels[pixel ..< pixel + 4]) == [255, 0, 0, 128])

        // Nothing new: nothing uploaded.
        _ = shaper.shape("€A")
        #expect(store.entries[font.texture.id]!.version == version! + 1)
    }

    @Test func aFullAtlasDrawsNothingMore() throws {
        let face = try typeface()
        // Room for the first few glyphs only.
        let font = BitmapFont.typeface(face, atlasSize: 16, store: TextureStore())
        let atlas = try atlas(of: font)
        #expect(atlas.isFull)
        let placed = font.glyphs.values.filter { !$0.region.isEmpty }
        #expect(!placed.isEmpty && placed.count < font.glyphs.count - 1)
        for glyph in placed {
            #expect(glyph.region.maxX <= 15 && glyph.region.maxY <= 15)
        }
        let line = try #require(font.shaper).shape("€")
        #expect(line[0].glyph.region.isEmpty)
        #expect(line[0].advance == 18)
    }

    @MainActor @Test func labelsDrawWithIt() throws {
        let face = try typeface()
        let font = BitmapFont.typeface(face, atlasSize: 256, store: TextureStore())
        let width = Label(text: "AB", font: font, fontSize: face.size).frame.size.x
        // Glyph bounds, at the face's size: A's 1.5-point-wide image from
        // its half-point bearing, to B's, 5 points along.
        #expect(abs(width - 6.5) < 0.01)
    }
}
