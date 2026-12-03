import Testing
import DynamicFonts
import DynamicRuntime
import RuntimeCore
import RuntimeNative

/// A host's font that answers with fixed records and writes down what it's
/// asked: two glyphs, A and B, and a fallback face for anything else.
final class ScriptedFontFace: FontFace {

    nonisolated(unsafe) static var calls: [String] = []

    nonisolated(unsafe) static var lastNumber: Int32 = 0

    let number: Int32

    let name: String

    var fallbacks: [Int32: ScriptedFontFace] = [:]

    init(name: String) {
        ScriptedFontFace.lastNumber += 1
        self.number = ScriptedFontFace.lastNumber
        self.name = name
    }

    static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> ScriptedFontFace? {
        calls.append("make \(name ?? "system") \(size) \(scale) \(weight) \(design)")
        guard name == nil || name == "Scripted" else { return nil }
        return ScriptedFontFace(name: name ?? "System")
    }

    static func registeredNames() -> String {
        "Scripted\nScripted-Bold\n"
    }

    func identifier() -> Int32 { number }

    func metrics() -> [UInt8] {
        ScriptedFontFace.calls.append("metrics")
        return FontRecords.encode(FontMetrics(ascent: 10, descent: 3, lineGap: 1, capHeight: 7, xHeight: 5, unitsPerEm: 1000))
    }

    func glyphs(_ characters: String) -> [UInt8] {
        FontRecords.encode(characters.unicodeScalars.map { Glyph($0 == "A" ? 1 : $0 == "B" ? 2 : 0) })
    }

    /// A and B from this face; anything else from a fallback.
    func shape(_ line: String, features: String) -> [UInt8] {
        ScriptedFontFace.calls.append("shape \(line) \(features)")
        var glyphs: [ShapedGlyph] = []
        var offset = 0
        for scalar in line.unicodeScalars {
            if scalar == "A" || scalar == "B" {
                glyphs.append(ShapedGlyph(glyph: Glyph(scalar == "A" ? 1 : 2), face: number, advance: 6, cluster: offset))
            } else {
                let fallback = fallbacks.values.first ?? ScriptedFontFace(name: "Fallback")
                fallbacks[fallback.number] = fallback
                glyphs.append(ShapedGlyph(glyph: Glyph(9), face: fallback.number, advance: 8, offsetY: -1, cluster: offset))
            }
            offset += String(scalar).utf8.count
        }
        return FontRecords.encode(glyphs)
    }

    func fallback(_ identifier: Int32) -> FontFace? {
        fallbacks[identifier]
    }

    func rasterize(_ glyphs: [UInt8]) -> [UInt8] {
        let glyphs = (try? FontRecords.decodeGlyphs(glyphs)) ?? []
        return FontRecords.encode(glyphs.map { glyph in
            glyph.index == 0 ? .empty
                : GlyphImage(width: 2, height: 3, bearingX: 1, bearingY: 3, pixels: [UInt8](repeating: UInt8(glyph.index), count: 6))
        })
    }

    func outline(_ glyph: Int32) -> [UInt8] {
        guard glyph == 1 else { return [] }
        return FontRecords.encode(GlyphOutline([.move(.init(0, 0)), .line(.init(3, 7)), .line(.init(6, 0)), .close]))
    }
}

@Suite(.serialized) struct DynamicFontsTests {

    // MARK: Records

    @Test func metricsRoundTrip() throws {
        let metrics = FontMetrics(ascent: 31, descent: 7.75, lineGap: 0.5, capHeight: 23.3, xHeight: 17.4, unitsPerEm: 2048)
        #expect(try FontRecords.decodeMetrics(FontRecords.encode(metrics)) == metrics)
        #expect(metrics.lineHeight == 31 + 7.75 + 0.5)
        #expect(throws: FontRecordError.truncated) { try FontRecords.decodeMetrics([1, 2, 3]) }
    }

    @Test func glyphsRoundTrip() throws {
        let glyphs = [Glyph(0), Glyph(1), Glyph(0xFFFF_FFFF)]
        let bytes = FontRecords.encode(glyphs)
        #expect(bytes.count == 12)
        #expect(Array(bytes[4 ..< 8]) == [1, 0, 0, 0])
        #expect(try FontRecords.decodeGlyphs(bytes) == glyphs)
        #expect(throws: FontRecordError.truncated) { try FontRecords.decodeGlyphs([1, 2]) }
    }

    @Test func shapedGlyphsRoundTrip() throws {
        let line = [
            ShapedGlyph(glyph: Glyph(36), face: 1, advance: 12.5, cluster: 0),
            ShapedGlyph(glyph: Glyph(812), face: -2, advance: 0, offsetX: -3.25, offsetY: 4, cluster: 7),
        ]
        let bytes = FontRecords.encode(line)
        #expect(bytes.count == 48)
        #expect(try FontRecords.decodeShaped(bytes) == line)
        #expect(throws: FontRecordError.truncated) { try FontRecords.decodeShaped(Array(bytes.dropLast())) }
    }

    @Test func imagesRoundTrip() throws {
        let images = [
            GlyphImage(width: 2, height: 2, bearingX: -1, bearingY: 9, pixels: [0, 64, 128, 255]),
            .empty,
            GlyphImage(width: 1, height: 1, bearingX: 0, bearingY: 1, isColor: true, pixels: [255, 0, 0, 255]),
        ]
        #expect(images[2].bytesPerPixel == 4 && images[0].bytesPerPixel == 1)
        #expect(try FontRecords.decodeImages(FontRecords.encode(images)) == images)
        // A header that promises more pixels than follow.
        #expect(throws: FontRecordError.truncated) { try FontRecords.decodeImages([4, 0, 4, 0, 0, 0, 0, 0, 0, 1, 2]) }
        // A side past the limit.
        var writer = FontByteWriter()
        writer.u16(UInt16(FontRecords.maximumImageSide + 1))
        writer.u16(1)
        writer.i16(0)
        writer.i16(0)
        writer.u8(0)
        #expect(throws: FontRecordError.tooLarge) { try FontRecords.decodeImages(writer.bytes) }
    }

    @Test func outlinesRoundTrip() throws {
        let outline = GlyphOutline([
            .move(.init(0, 0)), .line(.init(10, 0)), .quad(control: .init(12, 5), to: .init(10, 10)),
            .cubic(control1: .init(6, 12), control2: .init(2, 12), to: .init(0, 10)), .close,
        ])
        #expect(try FontRecords.decodeOutline(FontRecords.encode(outline)) == outline)
        #expect(throws: FontRecordError.unknownVerb(9)) { try FontRecords.decodeOutline([9]) }
        #expect(throws: FontRecordError.truncated) { try FontRecords.decodeOutline([0, 0, 0]) }
    }

    // MARK: The contract

    @Test func contractDescriptor() {
        let descriptor = FontFaceProxy.descriptor
        #expect(descriptor.name == "org.pureswift.fonts.Face")
        #expect(descriptor.staticMethods.map(\.key) == ["make:size:scale:weight:design:", "registeredNames"])
        #expect(descriptor.methods.map(\.key) == [
            "make:size:scale:weight:design:", "registeredNames", "identifier", "metrics", "glyphs:", "shape:features:",
            "fallback:", "rasterize:", "outline:",
        ])
    }

    // MARK: Typeface, through the runtime

    func register() {
        let native = NativeRuntime.shared
        native.capabilities = nil
        FontFaceProxy.register(ScriptedFontFace.self, in: native)
        ScriptedFontFace.calls = []
    }

    @Test func opensByNameOrTheSystemFont() throws {
        register()
        #expect(Typeface.named("Missing", size: 12) == nil)
        let named = try #require(Typeface.named("Scripted", size: 12, scale: 2))
        #expect(named.size == 12 && named.scale == 2)
        let system = try #require(Typeface.system(size: 17, weight: .semibold, design: .rounded))
        #expect(system.identifier != named.identifier)
        #expect(ScriptedFontFace.calls == ["make Missing 12.0 1.0 400 0", "make Scripted 12.0 2.0 400 0", "make system 17.0 1.0 600 2"])
        // Sizes the host would refuse aren't asked for.
        #expect(Typeface.named("Scripted", size: 0) == nil)
        #expect(Typeface.named("Scripted", size: .nan) == nil)
        #expect(ScriptedFontFace.calls.count == 3)
        #expect(Typeface.registeredNames == ["Scripted", "Scripted-Bold"])
    }

    @Test func readsMetricsOnce() throws {
        register()
        let typeface = try #require(Typeface.named("Scripted", size: 12))
        #expect(typeface.metrics.ascent == 10)
        #expect(typeface.metrics.lineHeight == 14)
        #expect(ScriptedFontFace.calls.filter { $0 == "metrics" }.count == 1)
    }

    @Test func shapesWithFallbacks() throws {
        register()
        let typeface = try #require(Typeface.named("Scripted", size: 12))
        #expect(typeface.glyphs(for: "AB?") == [Glyph(1), Glyph(2), Glyph(0)])
        let line = typeface.shape("Aé B", features: "-liga")
        #expect(ScriptedFontFace.calls.last == "shape Aé B -liga")
        #expect(line.map(\.cluster) == [0, 1, 3, 4])
        #expect(typeface.face(of: line[0]) === typeface)
        let fallback = typeface.face(of: line[1])
        #expect(fallback !== typeface && fallback.identifier == line[1].face)
        #expect(typeface.face(of: line[2]) === fallback)
        #expect(line[1].offsetY == -1)
        // A number the host doesn't know is this face.
        #expect(typeface.face(identifier: 9999) === typeface)
        #expect(typeface.shape("").isEmpty)
    }

    @Test func rasterizesAndOutlines() throws {
        register()
        let typeface = try #require(Typeface.named("Scripted", size: 12))
        let images = typeface.rasterize([Glyph(1), Glyph(0), Glyph(2)])
        #expect(images.count == 3)
        #expect(images[0].pixels == [1, 1, 1, 1, 1, 1] && images[1] == .empty && images[2].pixels.first == 2)
        #expect(typeface.rasterize([]).isEmpty)
        let outline = try #require(typeface.outline(Glyph(1)))
        #expect(outline.elements.count == 4)
        #expect(typeface.outline(Glyph(2)) == nil)
    }
}
