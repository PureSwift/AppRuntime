import DynamicRuntime

/// A font at a size: its metrics, its glyphs, shaped lines, glyph images
/// and outlines, for a guest that draws text itself
/// (`Documentation/Contracts/Fonts.md`). App code uses `Typeface`, which
/// wraps this contract.
///
/// Answers are packed little-endian records (`FontRecords`), since a
/// contract carries bytes and no arrays of numbers. Sizes, metrics,
/// advances and outlines are in points, y up; glyph images are in pixels,
/// at the size times the scale.
///
/// It needs no capability: fonts are the system's, and reading them says
/// nothing of the user's.
///
/// | Host | Implementation |
/// |---|---|
/// | iOS / macOS | Core Text |
/// | Linux | FreeType, HarfBuzz and Fontconfig |
/// | Android | `Typeface`, `Paint` and `TextShaper` |
/// | Browser | `FontFace` and `OffscreenCanvas` |
@DynamicRuntime("org.pureswift.fonts.Face")
public protocol FontFace: AnyObject {

    /// `name` is a PostScript or family name, or nil for the system's font
    /// with `weight` (100 to 900) and `design` (a `Typeface.Design` raw
    /// value). `size` in points, `scale` in pixels per point. Nil if there's
    /// no such font: a name the host doesn't have isn't swapped for another.
    static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> Self?

    /// The names the fonts in the app's bundle answer to, one per line.
    static func registeredNames() -> String

    /// This face's number, as a shaped glyph names the face it's from.
    func identifier() -> Int32

    /// Ascent, descent, line gap, cap height, x height and units per em:
    /// six f32s, in points (units per em in font units).
    func metrics() -> [UInt8]

    /// Each Unicode scalar's glyph in this face, a u32 each, 0 for none.
    /// No shaping and no fallback.
    func glyphs(_ characters: String) -> [UInt8]

    /// Shapes one line: `ShapedGlyph` records, in visual order. `features`
    /// are OpenType features as HarfBuzz writes them ("-liga,+ss01"), or
    /// empty for the font's defaults.
    func shape(_ line: String, features: String) -> [UInt8]

    /// A face `shape` used for characters this one lacks, by the identifier
    /// its glyphs carry. Nil for any other number.
    func fallback(_ identifier: Int32) -> FontFace?

    /// Glyph images for the glyphs given (u32s), in order: `GlyphImage`
    /// records.
    func rasterize(_ glyphs: [UInt8]) -> [UInt8]

    /// The glyph's outline, as a `GlyphOutline` record. Empty for a glyph
    /// that has none: a space, or an emoji drawn from a bitmap.
    func outline(_ glyph: Int32) -> [UInt8]
}
