import DynamicRuntime

/// A font at a size, for a guest that draws text itself: on its own GPU, in
/// a glyph atlas, as a mesh or a path.
///
/// ```swift
/// guard let face = Typeface.named("Avenir Next", size: 32, scale: 2)
///     ?? Typeface.system(size: 32, weight: .semibold, scale: 2) else { return }
/// let line = face.shape("Score: 120")
/// for glyph in line {
///     let image = face.face(of: glyph).rasterize([glyph.glyph])[0]
///     // draw `image` at the pen plus the glyph's offset; move the pen by its advance
/// }
/// ```
///
/// The host's font engine does the work (Core Text, FreeType with HarfBuzz),
/// so fonts, fallback and scripts are the platform's. Each call crosses to
/// the host once; cache what a frame reuses. Metrics, advances and outlines
/// are in points, y up; glyph images are in pixels, at `size` times
/// `scale`.
///
/// Guest-side only, over the `FontFace` contract. The guest is
/// single-threaded (§6.4).
public final class Typeface {

    /// A font's weight, as OpenType numbers it.
    public enum Weight: Int32, Sendable {
        case ultraLight = 100
        case thin = 200
        case light = 300
        case regular = 400
        case medium = 500
        case semibold = 600
        case bold = 700
        case heavy = 800
        case black = 900
    }

    /// The system font's design.
    public enum Design: Int32, Sendable {
        case `default` = 0
        case serif = 1
        case rounded = 2
        case monospaced = 3
    }

    let face: any FontFace

    /// The size it was asked for, in points.
    public let size: Float

    /// Pixels per point, for its glyph images.
    public let scale: Float

    /// The number its shaped glyphs carry when they're its own.
    public let identifier: Int32

    /// Fallback faces this one's shaping used, by identifier.
    private var fallbacks: [Int32: Typeface] = [:]

    private var madeMetrics: FontMetrics?

    init(face: any FontFace, size: Float, scale: Float) {
        self.face = face
        self.size = size
        self.scale = scale
        self.identifier = face.identifier()
    }

    // MARK: Opening

    /// A font by its PostScript or family name: one of the system's, or one
    /// in the app's bundle (`registeredNames`). Nil if the host has none by
    /// that name; it isn't swapped for another.
    public static func named(_ name: String, size: Float, scale: Float = 1) -> Typeface? {
        make(name: name, size: size, scale: scale, weight: .regular, design: .default)
    }

    /// The system's font.
    public static func system(size: Float, weight: Weight = .regular, design: Design = .default,
                              scale: Float = 1) -> Typeface? {
        make(name: nil, size: size, scale: scale, weight: weight, design: design)
    }

    static func make(name: String?, size: Float, scale: Float, weight: Weight, design: Design) -> Typeface? {
        guard size > 0, size.isFinite, scale > 0, scale.isFinite else { return nil }
        guard let face = FontFaceProxy.make(name: name, size: size, scale: scale, weight: weight.rawValue,
                                            design: design.rawValue) else { return nil }
        return Typeface(face: face, size: size, scale: scale)
    }

    /// The names the fonts in the app's bundle's `Fonts` folder answer to.
    public static var registeredNames: [String] {
        var names: [String] = []
        for line in FontFaceProxy.registeredNames().split(separator: "\n") where !line.isEmpty {
            names.append(String(line))
        }
        return names
    }

    // MARK: Reading

    /// Its vertical metrics, in points. Asked for once.
    public var metrics: FontMetrics {
        if let madeMetrics {
            return madeMetrics
        }
        let metrics = (try? FontRecords.decodeMetrics(face.metrics()))
            ?? FontMetrics(ascent: 0, descent: 0, lineGap: 0, capHeight: 0, xHeight: 0, unitsPerEm: 0)
        madeMetrics = metrics
        return metrics
    }

    /// Each Unicode scalar's glyph in this face, without shaping or
    /// fallback: index 0 where it has none. For an atlas made ahead of time.
    public func glyphs(for characters: String) -> [Glyph] {
        (try? FontRecords.decodeGlyphs(face.glyphs(characters))) ?? []
    }

    /// One line, shaped: its glyphs in visual order, with kerning,
    /// ligatures, marks and right-to-left runs applied, and characters this
    /// face lacks taken from fallback faces (`face(of:)`).
    ///
    /// - Parameter features: OpenType features to turn on or off, as
    ///   HarfBuzz writes them: `"-liga,+ss01"`.
    public func shape(_ line: String, features: String = "") -> [ShapedGlyph] {
        guard !line.isEmpty else { return [] }
        return (try? FontRecords.decodeShaped(face.shape(line, features: features))) ?? []
    }

    /// The face a shaped glyph is from: this one, or a fallback its shaping
    /// used. A fallback the host no longer knows is answered with this face.
    public func face(of glyph: ShapedGlyph) -> Typeface {
        face(identifier: glyph.face)
    }

    /// The face with this identifier: this one, or one of its fallbacks.
    public func face(identifier: Int32) -> Typeface {
        guard identifier != self.identifier else { return self }
        if let known = fallbacks[identifier] {
            return known
        }
        guard let fallback = face.fallback(identifier) else { return self }
        let typeface = Typeface(face: fallback, size: size, scale: scale)
        fallbacks[identifier] = typeface
        return typeface
    }

    /// Glyph images, in pixels, one for each glyph given, in order. All of
    /// them in one call to the host.
    public func rasterize(_ glyphs: [Glyph]) -> [GlyphImage] {
        guard !glyphs.isEmpty else { return [] }
        let images = (try? FontRecords.decodeImages(face.rasterize(FontRecords.encode(glyphs)))) ?? []
        guard images.count == glyphs.count else {
            return [GlyphImage](repeating: .empty, count: glyphs.count)
        }
        return images
    }

    /// The glyph's outline in points, y up. Nil for a glyph without one: a
    /// space, or an emoji drawn from a bitmap.
    public func outline(_ glyph: Glyph) -> GlyphOutline? {
        let bytes = face.outline(Int32(bitPattern: glyph.index))
        guard !bytes.isEmpty, let outline = try? FontRecords.decodeOutline(bytes), !outline.elements.isEmpty else {
            return nil
        }
        return outline
    }
}
