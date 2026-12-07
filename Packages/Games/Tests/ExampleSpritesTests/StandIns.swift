import DynamicFonts
import DynamicSprite

/// A host font with no engine behind it: each character a 6 by 8 box,
/// 8 points apart.
final class BoxFontFace: FontFace {

    static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> BoxFontFace? {
        BoxFontFace()
    }

    static func registeredNames() -> String { "" }

    func identifier() -> Int32 { 1 }

    func metrics() -> [UInt8] {
        FontRecords.encode(FontMetrics(ascent: 10, descent: 3, lineGap: 1, capHeight: 7, xHeight: 5, unitsPerEm: 1000))
    }

    func glyphs(_ characters: String) -> [UInt8] {
        FontRecords.encode(characters.unicodeScalars.map { Glyph($0.value) })
    }

    func shape(_ line: String, features: String) -> [UInt8] {
        var glyphs: [ShapedGlyph] = []
        var offset = 0
        for scalar in line.unicodeScalars {
            glyphs.append(ShapedGlyph(glyph: Glyph(scalar.value), face: 1, advance: 8, cluster: offset))
            offset += String(scalar).utf8.count
        }
        return FontRecords.encode(glyphs)
    }

    func fallback(_ identifier: Int32) -> FontFace? { nil }

    func rasterize(_ glyphs: [UInt8]) -> [UInt8] {
        let glyphs = (try? FontRecords.decodeGlyphs(glyphs)) ?? []
        return FontRecords.encode(glyphs.map { glyph in
            glyph.index == 0x20 ? .empty
                : GlyphImage(width: 6, height: 8, bearingX: 1, bearingY: 8, pixels: [UInt8](repeating: 255, count: 48))
        })
    }

    func outline(_ glyph: Int32) -> [UInt8] { [] }
}

/// A sound that writes down when it's played.
final class CountedSound: HostSceneAudio.Sound {

    nonisolated(unsafe) static var played: [String] = []

    let fileName: String

    var volume: Float = 1

    var pan: Float = 0

    var rate: Float = 1

    var numberOfLoops = 0

    var onFinish: (() -> Void)?

    init(_ fileName: String) {
        self.fileName = fileName
    }

    func play() { CountedSound.played.append(fileName) }

    func pause() { }

    func stop() { }
}
