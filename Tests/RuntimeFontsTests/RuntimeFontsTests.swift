import DynamicFiles
import DynamicFonts
import DynamicRuntime
import Foundation
import RuntimeHost
import RuntimeNative
import Testing
@testable import RuntimeFonts

/// Records what a module registers.
final class RecordingRegistrar: ContractRegistrar {

    var registered: [String] = []

    func register(_ descriptor: ContractDescriptor, statics: StaticMethodTable?) {
        registered.append(descriptor.name)
    }
}

/// An engine with one font, "Scripted", whose faces write down what they're
/// asked. Characters other than A and B come from one fallback face.
final class ScriptedEngine: FontEngine {

    var calls: [String] = []

    var registeredPaths: [String] = []

    lazy var fallbackFace = ScriptedEngineFace(engine: self, name: "Fallback")

    func makeFace(name: String?, size: Float, scale: Float, weight: Typeface.Weight, design: Typeface.Design)
        -> (any EngineFace)? {
        calls.append("make \(name ?? "system") \(size) \(scale) \(weight.rawValue) \(design.rawValue)")
        guard name == nil || name == "Scripted" else { return nil }
        return ScriptedEngineFace(engine: self, name: name ?? "System")
    }

    func register(fontFiles paths: [String]) -> [String] {
        registeredPaths += paths
        return paths.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".ttf", with: "") }
    }
}

final class ScriptedEngineFace: EngineFace {

    unowned let engine: ScriptedEngine

    let name: String

    init(engine: ScriptedEngine, name: String) {
        self.engine = engine
        self.name = name
    }

    var metrics: FontMetrics {
        FontMetrics(ascent: 10, descent: 3, lineGap: 1, capHeight: 7, xHeight: 5, unitsPerEm: 1000)
    }

    func glyphs(for characters: String) -> [UInt32] {
        characters.unicodeScalars.map { $0 == "A" ? 1 : $0 == "B" ? 2 : 0 }
    }

    func shape(_ line: String, features: [String]) -> [EngineShapedGlyph] {
        engine.calls.append("shape \(line) \(features)")
        var offset = 0
        return line.unicodeScalars.map { scalar in
            defer { offset += String(scalar).utf8.count }
            if scalar == "A" || scalar == "B" {
                return EngineShapedGlyph(glyph: scalar == "A" ? 1 : 2, advance: 6, cluster: offset)
            }
            return EngineShapedGlyph(glyph: 9, face: engine.fallbackFace, advance: 8, cluster: offset)
        }
    }

    func rasterize(_ glyph: UInt32) -> GlyphImage {
        engine.calls.append("rasterize \(glyph)")
        return glyph == 0 ? .empty
            : GlyphImage(width: 1, height: 1, bearingX: 0, bearingY: 1, pixels: [UInt8(truncatingIfNeeded: glyph)])
    }

    func outline(_ glyph: UInt32) -> GlyphOutline? {
        glyph == 1 ? GlyphOutline([.move(.init(0, 0)), .line(.init(1, 1)), .close]) : nil
    }
}

/// `HostFontFace` over an engine, as a host has it: what it checks, the
/// numbers it gives fallbacks, the bundle's fonts, and the contract through
/// the runtime as a guest calls it.
@Suite(.serialized) struct RuntimeFontsTests {

    let engine = ScriptedEngine()

    init() {
        HostFontFace.engine = engine
    }

    @Test func registersTheContract() {
        let registrar = RecordingRegistrar()
        HostFontsModule.register(in: registrar)
        #expect(registrar.registered == ["org.pureswift.fonts.Face"])
        #expect(HostFontsModule.contracts.map(\.name) == registrar.registered)
    }

    @Test func checksWhatItPassesTheEngine() {
        #expect(HostFontFace.make(name: "Scripted", size: 12, scale: 2, weight: 640, design: 2) != nil)
        // Weights round to a hundred within 100…900; unknown designs are the default.
        #expect(HostFontFace.make(name: nil, size: 12, scale: 1, weight: 40, design: 9) != nil)
        #expect(HostFontFace.make(name: nil, size: 12, scale: 1, weight: 2000, design: 3) != nil)
        #expect(engine.calls == ["make Scripted 12.0 2.0 600 2", "make system 12.0 1.0 100 0", "make system 12.0 1.0 900 3"])
        // Sizes, scales and names it refuses without asking.
        for (size, scale) in [(0, 1), (-1, 1), (12, 0), (Float.nan, 1), (12, .infinity), (4096, 2)] as [(Float, Float)] {
            #expect(HostFontFace.make(name: "Scripted", size: size, scale: scale, weight: 400, design: 0) == nil)
        }
        #expect(HostFontFace.make(name: "", size: 12, scale: 1, weight: 400, design: 0) == nil)
        #expect(engine.calls.count == 3)
        #expect(HostFontFace.make(name: "Missing", size: 12, scale: 1, weight: 400, design: 0) == nil)
    }

    @Test func hasNoFontsWithoutAnEngine() {
        HostFontFace.engine = nil
        #expect(HostFontFace.make(name: nil, size: 12, scale: 1, weight: 400, design: 0) == nil)
        #expect(HostFontFace.register(fontFiles: ["/a.ttf"]) == [])
    }

    @Test func numbersFallbacks() throws {
        let face = try #require(HostFontFace.make(name: "Scripted", size: 12, scale: 1, weight: 400, design: 0))
        let other = try #require(HostFontFace.make(name: "Scripted", size: 12, scale: 1, weight: 400, design: 0))
        #expect(face.identifier() != other.identifier())
        let line = try FontRecords.decodeShaped(face.shape("Aé中", features: "-liga, +ss01"))
        #expect(engine.calls.last == "shape Aé中 [\"-liga\", \"+ss01\"]")
        #expect(line.map(\.cluster) == [0, 1, 3])
        #expect(line[0].face == face.identifier())
        // One fallback face, one number, the same each time.
        #expect(line[1].face == line[2].face && line[1].face != face.identifier())
        #expect(try FontRecords.decodeShaped(face.shape("é", features: "")).first?.face == line[1].face)
        let fallback = try #require(face.fallback(line[1].face) as? HostFontFace)
        #expect(fallback.identifier() == line[1].face)
        #expect(face.fallback(face.identifier()) == nil)
        #expect(face.fallback(9999) == nil)
        #expect(face.shape("", features: "").isEmpty)
    }

    @Test func rasterizesWithinALimit() throws {
        let face = try #require(HostFontFace.make(name: "Scripted", size: 12, scale: 1, weight: 400, design: 0))
        let images = try FontRecords.decodeImages(face.rasterize(FontRecords.encode([Glyph(1), Glyph(0), Glyph(2)])))
        #expect(images.map(\.pixels) == [[1], [], [2]])
        // Bytes that aren't glyphs, or too many glyphs, ask nothing of the engine.
        engine.calls = []
        #expect(face.rasterize([1, 2, 3]).isEmpty)
        let many = [Glyph](repeating: Glyph(1), count: HostFontFace.maximumRasterized + 1)
        #expect(face.rasterize(FontRecords.encode(many)).isEmpty)
        #expect(engine.calls.isEmpty)
        #expect(try FontRecords.decodeOutline(face.outline(1)).elements.count == 3)
        #expect(face.outline(2).isEmpty)
    }

    @Test func registersTheBundlesFontsOnce() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("fonts-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: bundle + "/Fonts", withIntermediateDirectories: true)
        for name in ["B.otf", "A.ttf", "OFL.txt", "C.TTC"] {
            FileManager.default.createFile(atPath: bundle + "/Fonts/" + name, contents: Data())
        }
        #expect(HostFontFace.fontFiles(in: bundle + "/Fonts").map { ($0 as NSString).lastPathComponent } == ["A.ttf", "B.otf", "C.TTC"])
        try HostFiles.configure(HostFiles.Configuration(directories: [.bundle: bundle]))
        HostFontsModule.registeredBundle = false
        HostFontsModule.registerBundleFonts()
        HostFontsModule.registerBundleFonts()
        #expect(engine.registeredPaths.count == 3)
        #expect(HostFontFace.registeredNames().split(separator: "\n").contains("A"))
    }

    /// As a guest calls it.
    @Test func throughTheContract() throws {
        let native = NativeRuntime.shared
        native.capabilities = nil
        HostFontsModule.register(in: native)
        let typeface = try #require(Typeface.named("Scripted", size: 12, scale: 2))
        #expect(typeface.metrics.lineHeight == 14)
        let line = typeface.shape("AB?")
        #expect(line.map(\.glyph) == [Glyph(1), Glyph(2), Glyph(9)])
        #expect(typeface.face(of: line[0]) === typeface)
        #expect(typeface.face(of: line[2]) !== typeface)
        #expect(typeface.rasterize(line.map(\.glyph)).map(\.pixels) == [[1], [2], [9]])
        #expect(typeface.outline(Glyph(1)) != nil)
        #expect(Typeface.named("Missing", size: 12) == nil)
    }
}
