import DynamicFonts
import DynamicRuntime
import Foundation

/// The `FontFace` contract over a host's `FontEngine`: what every host
/// written in Swift shares. The engine is the host's: DarwinAppRuntime's
/// `DarwinFonts` gives it Core Text, LinuxAppRuntime's `LinuxFonts`
/// FreeType, HarfBuzz and Fontconfig, before the app starts:
///
/// ```swift
/// HostFontFace.engine = CoreTextFontEngine()   // DarwinFonts
/// HostFontsModule.register(in: runtime)        // registers the bundle's Fonts folder too
/// ```
///
/// Without an engine there are no fonts: `make` answers nil, and the guest
/// can say so. Main thread only.
public final class HostFontFace: FontFace {

    // MARK: The host's settings

    /// The font engine: nil until the host sets one.
    nonisolated(unsafe) public static var engine: (any FontEngine)?

    /// The names the bundle's fonts answer to, as `register(fontFiles:)`
    /// found them.
    nonisolated(unsafe) public private(set) static var registeredFontNames: [String] = []

    nonisolated(unsafe) static var lastIdentifier: Int32 = 0

    /// Makes the font files available by name through the engine, as the
    /// bundle's are at launch.
    @discardableResult
    public static func register(fontFiles paths: [String]) -> [String] {
        guard let engine, !paths.isEmpty else { return [] }
        let names = engine.register(fontFiles: paths)
        for name in names where !registeredFontNames.contains(name) {
            registeredFontNames.append(name)
        }
        return names
    }

    /// The font files in a folder: `.ttf`, `.otf`, `.ttc` and `.otc`, sorted.
    public static func fontFiles(in folder: String) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        return names
            .filter { ["ttf", "otf", "ttc", "otc"].contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted()
            .map { (folder as NSString).appendingPathComponent($0) }
    }

    // MARK: A face

    let face: any EngineFace

    let number: Int32

    let size: Float

    let scale: Float

    /// The fallbacks this face's shaping has used, by number and by the
    /// engine's face.
    private var fallbacks: [Int32: HostFontFace] = [:]

    private var fallbackNumbers: [ObjectIdentifier: Int32] = [:]

    init(_ face: any EngineFace, size: Float, scale: Float) {
        HostFontFace.lastIdentifier &+= 1
        if HostFontFace.lastIdentifier <= 0 {
            HostFontFace.lastIdentifier = 1
        }
        self.face = face
        self.number = HostFontFace.lastIdentifier
        self.size = size
        self.scale = scale
    }

    public static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> HostFontFace? {
        guard let engine, size > 0, size.isFinite, scale > 0, scale.isFinite, size * scale <= 4096 else {
            return nil
        }
        let weight = Typeface.Weight(rawValue: (min(max(weight, 100), 900) + 50) / 100 * 100) ?? .regular
        let design = Typeface.Design(rawValue: design) ?? .default
        if let name, name.isEmpty { return nil }
        guard let face = engine.makeFace(name: name, size: size, scale: scale, weight: weight, design: design) else {
            return nil
        }
        return HostFontFace(face, size: size, scale: scale)
    }

    public static func registeredNames() -> String {
        registeredFontNames.joined(separator: "\n")
    }

    public func identifier() -> Int32 {
        number
    }

    public func metrics() -> [UInt8] {
        FontRecords.encode(face.metrics)
    }

    public func glyphs(_ characters: String) -> [UInt8] {
        FontRecords.encode(face.glyphs(for: characters).map(Glyph.init))
    }

    public func shape(_ line: String, features: String) -> [UInt8] {
        guard !line.isEmpty else { return [] }
        let shaped = face.shape(line, features: featureList(features)).map { glyph in
            ShapedGlyph(glyph: Glyph(glyph.glyph), face: glyph.face.map(number(of:)) ?? number,
                        advance: glyph.advance, offsetX: glyph.offsetX, offsetY: glyph.offsetY, cluster: glyph.cluster)
        }
        return FontRecords.encode(shaped)
    }

    /// The number a fallback face's glyphs carry, given the first time it's
    /// used.
    func number(of fallback: any EngineFace) -> Int32 {
        if fallback === face {
            return number
        }
        let key = ObjectIdentifier(fallback)
        if let known = fallbackNumbers[key] {
            return known
        }
        let host = HostFontFace(fallback, size: size, scale: scale)
        fallbackNumbers[key] = host.number
        fallbacks[host.number] = host
        return host.number
    }

    public func fallback(_ identifier: Int32) -> FontFace? {
        fallbacks[identifier]
    }

    /// At most this many glyphs in one call: a bad count would otherwise
    /// ask the engine for a great deal of work.
    static let maximumRasterized = 4096

    public func rasterize(_ glyphs: [UInt8]) -> [UInt8] {
        guard let glyphs = try? FontRecords.decodeGlyphs(glyphs), glyphs.count <= HostFontFace.maximumRasterized else {
            return []
        }
        return FontRecords.encode(glyphs.map { face.rasterize($0.index) })
    }

    public func outline(_ glyph: Int32) -> [UInt8] {
        guard let outline = face.outline(UInt32(bitPattern: glyph)) else { return [] }
        return FontRecords.encode(outline)
    }
}
