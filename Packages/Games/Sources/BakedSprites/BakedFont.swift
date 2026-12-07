//
//  BakedFont.swift
//  BakedSprites
//

import SpriteCore

/// A bitmap font as `sprite-bake` writes it from a BMFont file: a
/// `.spritefont` index next to one PNG holding every glyph, so a guest only
/// cuts glyphs out of it.
///
/// The index, little-endian:
///
/// ```
/// "SPFN"  u16 version  u16 reserved
/// string image file name   u8 filtering (0 nearest, 1 linear)
/// f32 line height, base (top of a line to its baseline), size
/// u32 glyph count, then each glyph:
///     u32 Unicode scalar
///     f32 x, y, width, height (pixels in the image, from the top left)
///     f32 x offset, y offset (the glyph's top left from the pen at the top of the line)
///     f32 advance
/// u32 kerning count, then each pair:
///     u32 first scalar, u32 second scalar, f32 amount
/// ```
///
/// A string is a `u32` byte count and its UTF-8.
public struct BakedFont: Equatable, Sendable {

    public static let magic: [UInt8] = Array("SPFN".utf8)

    public static let version: UInt16 = 1

    /// The index's file extension.
    public static let fileExtension = "spritefont"

    public struct Glyph: Equatable, Sendable {

        public var scalar: UInt32

        /// Pixels in the image, from its top left.
        public var rect: Rect

        /// The glyph's top left from the pen at the top of the line.
        public var offset: Vector2

        public var advance: Float

        public init(scalar: UInt32, rect: Rect, offset: Vector2, advance: Float) {
            self.scalar = scalar
            self.rect = rect
            self.offset = offset
            self.advance = advance
        }
    }

    public struct Kerning: Equatable, Sendable {

        public var first: UInt32

        public var second: UInt32

        public var amount: Float

        public init(first: UInt32, second: UInt32, amount: Float) {
            self.first = first
            self.second = second
            self.amount = amount
        }
    }

    /// The glyphs' PNG, next to the index.
    public var image: String

    public var filtering: TextureFiltering

    public var lineHeight: Float

    /// From the top of a line to its baseline.
    public var base: Float

    /// The size the font was made at, which a label's `fontSize` scales from.
    public var size: Float

    public var glyphs: [Glyph]

    public var kernings: [Kerning]

    public init(image: String, filtering: TextureFiltering, lineHeight: Float, base: Float, size: Float,
                glyphs: [Glyph], kernings: [Kerning] = []) {
        self.image = image
        self.filtering = filtering
        self.lineHeight = lineHeight
        self.base = base
        self.size = size
        self.glyphs = glyphs
        self.kernings = kernings
    }

    public func encoded() -> [UInt8] {
        var writer = BakedWriter(magic: Self.magic, version: Self.version)
        writer.write(image)
        writer.write(filtering.bakedValue)
        writer.write(lineHeight)
        writer.write(base)
        writer.write(size)
        writer.write(count: glyphs.count)
        for glyph in glyphs {
            writer.write(glyph.scalar)
            writer.write(glyph.rect)
            writer.write(glyph.offset)
            writer.write(glyph.advance)
        }
        writer.write(count: kernings.count)
        for kerning in kernings {
            writer.write(kerning.first)
            writer.write(kerning.second)
            writer.write(kerning.amount)
        }
        return writer.bytes
    }

    public init(baked bytes: [UInt8]) throws(BakedFormatError) {
        var reader = try BakedReader(bytes, magic: Self.magic, version: Self.version)
        image = try reader.readString()
        filtering = try TextureFiltering(bakedValue: reader.readUInt8())
        lineHeight = try reader.readFloat()
        base = try reader.readFloat()
        size = try reader.readFloat()
        guard lineHeight > 0, size > 0 else { throw .invalidValue }
        let glyphCount = try reader.readCount(elementSize: 32)
        var glyphs: [Glyph] = []
        for _ in 0 ..< glyphCount {
            let scalar = try reader.readUInt32()
            guard Unicode.Scalar(scalar) != nil else { throw .invalidValue }
            let rect = try reader.readRect()
            let offset = Vector2(try reader.readFloat(), try reader.readFloat())
            glyphs.append(Glyph(scalar: scalar, rect: rect, offset: offset, advance: try reader.readFloat()))
        }
        let kerningCount = try reader.readCount(elementSize: 12)
        var kernings: [Kerning] = []
        for _ in 0 ..< kerningCount {
            let first = try reader.readUInt32()
            let second = try reader.readUInt32()
            guard Unicode.Scalar(first) != nil, Unicode.Scalar(second) != nil else { throw .invalidValue }
            kernings.append(Kerning(first: first, second: second, amount: try reader.readFloat()))
        }
        try reader.finish()
        self.glyphs = glyphs
        self.kernings = kernings
    }
}
