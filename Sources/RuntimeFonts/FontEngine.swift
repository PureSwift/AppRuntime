import DynamicFonts

/// A platform's font engine: Core Text, FreeType with HarfBuzz, Android's
/// `Typeface`. `HostFontFace` answers the `FontFace` contract over one.
///
/// Called on the main thread. Sizes are in points and images in pixels at
/// the size times the scale, as `FontFace` says.
public protocol FontEngine: AnyObject {

    /// A font by its PostScript or family name, or the system's when
    /// `name` is nil. Nil when there's no font by that name: the engine
    /// mustn't answer with another.
    func makeFace(name: String?, size: Float, scale: Float, weight: Typeface.Weight, design: Typeface.Design)
        -> (any EngineFace)?

    /// Makes the font files at these paths available by name, to `makeFace`
    /// and as fallbacks. Returns the names each answers to: PostScript names,
    /// one for each face in each file. A file that isn't a font is skipped.
    func register(fontFiles paths: [String]) -> [String]
}

/// One face of a `FontEngine`, at a size.
public protocol EngineFace: AnyObject {

    var metrics: FontMetrics { get }

    /// Each Unicode scalar's glyph, 0 where the face has none.
    func glyphs(for characters: String) -> [UInt32]

    /// One line, shaped, in visual order. Glyphs from a fallback face name
    /// it; those from this face name nil. Clusters are UTF-8 offsets.
    func shape(_ line: String, features: [String]) -> [EngineShapedGlyph]

    /// The glyph's image in pixels; `.empty` for one with no ink.
    func rasterize(_ glyph: UInt32) -> GlyphImage

    /// The glyph's outline in points, y up; nil when it has none.
    func outline(_ glyph: UInt32) -> GlyphOutline?
}

/// A glyph an engine placed, with the face it's from when that isn't the
/// face that shaped it.
public struct EngineShapedGlyph {

    public var glyph: UInt32

    /// A fallback face, or nil for the face that shaped the line. An engine
    /// answers with the same object each time it uses the same fallback.
    public var face: (any EngineFace)?

    public var advance: Float

    public var offsetX: Float

    public var offsetY: Float

    public var cluster: Int

    public init(glyph: UInt32, face: (any EngineFace)? = nil, advance: Float, offsetX: Float = 0, offsetY: Float = 0,
                cluster: Int) {
        self.glyph = glyph
        self.face = face
        self.advance = advance
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.cluster = cluster
    }
}

/// Splits a feature list as HarfBuzz writes it: `"-liga,+ss01"`, commas or
/// spaces between.
func featureList(_ features: String) -> [String] {
    features.split { $0 == "," || $0 == " " }.map(String.init)
}
