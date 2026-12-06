//
//  TypefaceFont.swift
//  DynamicSprite
//

import DynamicFonts
import SpriteCore
import SpriteGraph

public extension BitmapFont {

    /// A label font drawn by the host's font engine: the system's fonts, or
    /// ones in the app's bundle, with the host's shaping and fallback.
    ///
    /// ```swift
    /// let face = Typeface.system(size: 24, weight: .bold, scale: 2)!
    /// let score = Label(text: "Score: 0", font: .typeface(face), fontSize: face.size)
    /// ```
    ///
    /// - The atlas starts with printable ASCII and Latin-1. A glyph a line
    ///   needs that isn't there yet, from this face or a fallback, is
    ///   rasterized and added the first time the line is shaped.
    /// - Each line is shaped by the host once; the result is kept.
    /// - Glyphs are drawn at the face's `size` times its `scale`, which is
    ///   the font's `size`: a label at `fontSize` `face.size` draws text
    ///   that big in the scene, sharp on a surface with that scale.
    /// - A full atlas draws further glyphs as nothing, and says so once.
    ///
    /// - Parameters:
    ///   - features: OpenType features as HarfBuzz writes them: `"-liga"`.
    ///   - atlasSize: The atlas texture's side, in pixels.
    ///   - store: Where the atlas texture goes.
    static func typeface(_ face: Typeface, features: String = "", atlasSize: Int = 1024,
                         store: TextureStore = .shared) -> BitmapFont {
        let atlas = TypefaceAtlas(face, features: features, side: atlasSize, store: store)
        let metrics = face.metrics
        let scale = face.scale
        return BitmapFont(
            texture: atlas.texture,
            glyphs: atlas.characterGlyphs(TypefaceAtlas.defaultCharacters),
            lineHeight: metrics.lineHeight * scale,
            baseline: metrics.ascent * scale,
            descent: metrics.descent * scale,
            size: face.size * scale,
            shaper: TypefaceShaper(atlas: atlas)
        )
    }
}

/// Shapes a font's lines with its typeface, adding glyphs to its atlas.
struct TypefaceShaper: TextShaper, @unchecked Sendable {

    /// The guest has one thread, and a host build's labels shape on the
    /// main thread.
    let atlas: TypefaceAtlas

    func shape(_ line: String) -> [PositionedGlyph] {
        atlas.shape(line)
    }
}

/// A typeface's glyphs, rasterized by the host as they're first needed and
/// shelf-packed into one texture.
final class TypefaceAtlas {

    /// Printable ASCII and Latin-1.
    static let defaultCharacters: String = {
        var characters = ""
        for value in UInt32(0x20) ... 0x7E {
            characters.unicodeScalars.append(Unicode.Scalar(value)!)
        }
        for value in UInt32(0xA0) ... 0xFF {
            characters.unicodeScalars.append(Unicode.Scalar(value)!)
        }
        return characters
    }()

    /// Lines kept at most; past it, the cache starts again.
    static let lineLimit = 512

    /// Pixels between glyphs, so filtering doesn't bleed one into another.
    static let padding = 1

    /// A glyph of a face.
    struct Key: Hashable {

        var face: Int32

        var index: UInt32
    }

    let typeface: Typeface

    let features: String

    let store: TextureStore

    let texture: Texture

    /// Straight-alpha RGBA: white, with the glyphs' coverage as alpha.
    private(set) var image: PixelBuffer

    private(set) var glyphs: [Key: BitmapFont.Glyph] = [:]

    private var lines: [String: [PositionedGlyph]] = [:]

    /// The shelf being filled: where the next glyph goes, and its height.
    private var penX = TypefaceAtlas.padding

    private var penY = TypefaceAtlas.padding

    private var shelfHeight = 0

    private(set) var isFull = false

    /// The host calls made to shape lines, for tests.
    private(set) var shapeCount = 0

    init(_ typeface: Typeface, features: String, side: Int, store: TextureStore) {
        self.typeface = typeface
        self.features = features
        self.store = store
        // White everywhere, so filtering at a glyph's edge doesn't darken it.
        let side = max(side, 16)
        image = PixelBuffer(width: side, height: side, fill: Color(red: 1, green: 1, blue: 1, alpha: 0))
        texture = store.makeTexture(image)
    }

    /// The glyphs of characters on their own, for drawing without shaping:
    /// one shaped line, without ligatures or kerning, read back by cluster.
    func characterGlyphs(_ characters: String) -> [Character: BitmapFont.Glyph] {
        let shaped = typeface.shape(characters, features: features.isEmpty ? "-liga,-kern" : features + ",-liga,-kern")
        add(shaped)
        var starts: [Int: Character] = [:]
        var offset = 0
        for character in characters {
            starts[offset] = character
            offset += character.utf8.count
        }
        var result: [Character: BitmapFont.Glyph] = [:]
        var seen: Set<Int> = []
        for glyph in shaped where seen.insert(glyph.cluster).inserted {
            guard let character = starts[glyph.cluster], let placed = glyphs[key(glyph)] else { continue }
            result[character] = BitmapFont.Glyph(region: placed.region, offset: placed.offset,
                                                 advance: glyph.advance * typeface.scale)
        }
        return result
    }

    func shape(_ line: String) -> [PositionedGlyph] {
        if let shaped = lines[line] { return shaped }
        shapeCount += 1
        let shaped = typeface.shape(line, features: features)
        add(shaped)
        let scale = typeface.scale
        var placed: [PositionedGlyph] = []
        placed.reserveCapacity(shaped.count)
        for glyph in shaped {
            // Offsets are y up in points; a label's are y down in pixels.
            placed.append(PositionedGlyph(glyph: glyphs[key(glyph)]!, advance: glyph.advance * scale,
                                          offset: Vector2(glyph.offsetX * scale, -glyph.offsetY * scale)))
        }
        if lines.count >= Self.lineLimit { lines.removeAll() }
        lines[line] = placed
        return placed
    }

    private func key(_ glyph: ShapedGlyph) -> Key {
        Key(face: glyph.face, index: glyph.glyph.index)
    }

    /// Rasterizes the glyphs the atlas doesn't have, a host call for each
    /// face they're from, and uploads the atlas once.
    private func add(_ shaped: [ShapedGlyph]) {
        var missing: [Int32: (face: Typeface, glyphs: [Glyph])] = [:]
        var order: [Int32] = []
        var wanted: Set<Key> = []
        for glyph in shaped {
            let key = key(glyph)
            guard glyphs[key] == nil, wanted.insert(key).inserted else { continue }
            if missing[glyph.face] == nil {
                missing[glyph.face] = (typeface.face(of: glyph), [])
                order.append(glyph.face)
            }
            missing[glyph.face]!.glyphs.append(glyph.glyph)
        }
        guard !order.isEmpty else { return }
        // Each face's glyphs are placed from its own ascent.
        for faceID in order {
            let (face, faceGlyphs) = missing[faceID]!
            let images = face.rasterize(faceGlyphs)
            let ascent = typeface.metrics.ascent * typeface.scale
            for (index, glyph) in faceGlyphs.enumerated() {
                let image = index < images.count ? images[index] : .empty
                let region = place(image)
                glyphs[Key(face: faceID, index: glyph.index)] = BitmapFont.Glyph(
                    region: region,
                    offset: Vector2(Float(image.bearingX), ascent - Float(image.bearingY)),
                    // Shaping gives each placement its advance.
                    advance: 0)
            }
        }
        try? store.updateTexture(texture, with: image)
    }

    /// Copies a glyph image into the atlas, and gives its region: empty for
    /// an empty image, or one that doesn't fit.
    private func place(_ glyph: GlyphImage) -> Rect {
        let width = glyph.width, height = glyph.height
        guard width > 0, height > 0, glyph.pixels.count >= width * height * glyph.bytesPerPixel else {
            return .zero
        }
        let padding = Self.padding
        if penX + width + padding > image.width {
            penX = padding
            penY += shelfHeight + padding
            shelfHeight = 0
        }
        guard penX + width + padding <= image.width, penY + height + padding <= image.height else {
            if !isFull {
                isFull = true
                print("A typeface's glyph atlas is full: glyphs it hasn't drawn yet draw as nothing.")
            }
            return .zero
        }
        let x = penX, y = penY
        penX += width + padding
        shelfHeight = max(shelfHeight, height)
        for row in 0 ..< height {
            for column in 0 ..< width {
                let target = ((y + row) * image.width + x + column) * 4
                let source = row * width + column
                if glyph.isColor {
                    // Premultiplied from the host; the store wants it straight.
                    let alpha = glyph.pixels[source * 4 + 3]
                    for channel in 0 ..< 3 {
                        let value = glyph.pixels[source * 4 + channel]
                        image.pixels[target + channel] = alpha == 0
                            ? 0 : UInt8(min(255, (Int(value) * 255 + Int(alpha) / 2) / Int(alpha)))
                    }
                    image.pixels[target + 3] = alpha
                } else {
                    image.pixels[target + 3] = glyph.pixels[source]
                }
            }
        }
        return Rect(x: Float(x), y: Float(y), width: Float(width), height: Float(height))
    }
}
