/// A glyph: its index in the face it's from. Index 0 is the face's
/// "missing" glyph.
public struct Glyph: Hashable, Sendable {

    public var index: UInt32

    public init(_ index: UInt32) {
        self.index = index
    }
}

/// A face's vertical metrics, in points.
public struct FontMetrics: Equatable, Sendable {

    /// From the baseline up to the top of the tallest glyphs.
    public var ascent: Float

    /// From the baseline down to the bottom of the lowest glyphs: positive.
    public var descent: Float

    /// The space the font asks for between one line's descent and the
    /// next's ascent.
    public var lineGap: Float

    public var capHeight: Float

    public var xHeight: Float

    /// Font units in an em: what an outline's coordinates would be in at
    /// size 1 em. Informational.
    public var unitsPerEm: Float

    public init(ascent: Float, descent: Float, lineGap: Float, capHeight: Float, xHeight: Float, unitsPerEm: Float) {
        self.ascent = ascent
        self.descent = descent
        self.lineGap = lineGap
        self.capHeight = capHeight
        self.xHeight = xHeight
        self.unitsPerEm = unitsPerEm
    }

    /// From one baseline to the next.
    public var lineHeight: Float {
        ascent + descent + lineGap
    }
}

/// A glyph placed by shaping, in visual order. The pen starts at 0 and moves
/// right by each `advance`; the glyph is drawn at the pen plus its offset.
public struct ShapedGlyph: Equatable, Sendable {

    public var glyph: Glyph

    /// The face it's from: the shaping face's `identifier`, or a fallback's
    /// (`Typeface.face(of:)`).
    public var face: Int32

    /// How far the pen moves after it, kerning included, in points.
    public var advance: Float

    /// Where it's drawn relative to the pen, in points, y up: how a mark
    /// sits over its base.
    public var offsetX: Float

    public var offsetY: Float

    /// The UTF-8 offset in the line of the first character it came from.
    /// Glyphs of one cluster (a ligature, a base and its marks) share it.
    public var cluster: Int

    public init(glyph: Glyph, face: Int32, advance: Float, offsetX: Float = 0, offsetY: Float = 0, cluster: Int) {
        self.glyph = glyph
        self.face = face
        self.advance = advance
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.cluster = cluster
    }
}

/// A rasterized glyph, in pixels at the face's size times its scale.
public struct GlyphImage: Equatable, Sendable {

    public var width: Int

    public var height: Int

    /// From the pen to the image's left edge, in pixels.
    public var bearingX: Int

    /// From the baseline up to the image's top edge, in pixels.
    public var bearingY: Int

    /// Whether `pixels` are premultiplied RGBA, four bytes a pixel, as an
    /// emoji's are. Otherwise they're coverage, one byte a pixel.
    public var isColor: Bool

    /// Rows from the top, `width` pixels each, with no padding.
    public var pixels: [UInt8]

    public init(width: Int, height: Int, bearingX: Int, bearingY: Int, isColor: Bool = false, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.bearingX = bearingX
        self.bearingY = bearingY
        self.isColor = isColor
        self.pixels = pixels
    }

    /// An image with nothing in it, as a space has.
    public static var empty: GlyphImage {
        GlyphImage(width: 0, height: 0, bearingX: 0, bearingY: 0, pixels: [])
    }

    /// Bytes a pixel: 4 for color, 1 for coverage.
    public var bytesPerPixel: Int {
        isColor ? 4 : 1
    }
}

/// A glyph's outline, in points, y up, with the pen's origin at 0.
public struct GlyphOutline: Equatable, Sendable {

    public struct Point: Equatable, Sendable {

        public var x: Float

        public var y: Float

        public init(_ x: Float, _ y: Float) {
            self.x = x
            self.y = y
        }
    }

    public enum Element: Equatable, Sendable {
        case move(Point)
        case line(Point)
        case quad(control: Point, to: Point)
        case cubic(control1: Point, control2: Point, to: Point)
        case close
    }

    public var elements: [Element]

    public init(_ elements: [Element]) {
        self.elements = elements
    }
}

/// A record that didn't decode: the host sent fewer bytes than it says, or
/// a kind this guest doesn't know.
public enum FontRecordError: Error, Equatable, Sendable {
    case truncated
    case unknownVerb(UInt8)
    case tooLarge
}

/// How `FontFace`'s answers are written: little-endian, fixed widths. The
/// host encodes with these and the guest decodes with them, so both sides
/// agree.
public enum FontRecords {

    /// A glyph image larger than this on a side is refused: no glyph is
    /// that big, and a bad size would ask for a great deal of memory.
    public static let maximumImageSide = 4096

    // MARK: Metrics: six f32s

    public static func encode(_ metrics: FontMetrics) -> [UInt8] {
        var writer = FontByteWriter()
        writer.float(metrics.ascent)
        writer.float(metrics.descent)
        writer.float(metrics.lineGap)
        writer.float(metrics.capHeight)
        writer.float(metrics.xHeight)
        writer.float(metrics.unitsPerEm)
        return writer.bytes
    }

    public static func decodeMetrics(_ bytes: [UInt8]) throws(FontRecordError) -> FontMetrics {
        var reader = FontByteReader(bytes)
        return FontMetrics(
            ascent: try reader.float(),
            descent: try reader.float(),
            lineGap: try reader.float(),
            capHeight: try reader.float(),
            xHeight: try reader.float(),
            unitsPerEm: try reader.float())
    }

    // MARK: Glyphs: a u32 each

    public static func encode(_ glyphs: [Glyph]) -> [UInt8] {
        var writer = FontByteWriter()
        for glyph in glyphs {
            writer.u32(glyph.index)
        }
        return writer.bytes
    }

    public static func decodeGlyphs(_ bytes: [UInt8]) throws(FontRecordError) -> [Glyph] {
        guard bytes.count % 4 == 0 else { throw .truncated }
        var reader = FontByteReader(bytes)
        var glyphs: [Glyph] = []
        glyphs.reserveCapacity(bytes.count / 4)
        while !reader.isAtEnd {
            glyphs.append(Glyph(try reader.u32()))
        }
        return glyphs
    }

    // MARK: Shaped glyphs: u32 glyph, i32 face, f32 advance, f32 x, f32 y, u32 cluster

    public static func encode(_ glyphs: [ShapedGlyph]) -> [UInt8] {
        var writer = FontByteWriter()
        for glyph in glyphs {
            writer.u32(glyph.glyph.index)
            writer.u32(UInt32(bitPattern: glyph.face))
            writer.float(glyph.advance)
            writer.float(glyph.offsetX)
            writer.float(glyph.offsetY)
            writer.u32(UInt32(clamping: max(0, glyph.cluster)))
        }
        return writer.bytes
    }

    public static func decodeShaped(_ bytes: [UInt8]) throws(FontRecordError) -> [ShapedGlyph] {
        guard bytes.count % 24 == 0 else { throw .truncated }
        var reader = FontByteReader(bytes)
        var glyphs: [ShapedGlyph] = []
        glyphs.reserveCapacity(bytes.count / 24)
        while !reader.isAtEnd {
            let glyph = Glyph(try reader.u32())
            let face = Int32(bitPattern: try reader.u32())
            let advance = try reader.float()
            let offsetX = try reader.float()
            let offsetY = try reader.float()
            let cluster = Int(try reader.u32())
            glyphs.append(ShapedGlyph(glyph: glyph, face: face, advance: advance, offsetX: offsetX, offsetY: offsetY,
                                      cluster: cluster))
        }
        return glyphs
    }

    // MARK: Glyph images: u16 width, u16 height, i16 bearing x, i16 bearing y, u8 flags (1: color), pixels

    public static func encode(_ images: [GlyphImage]) -> [UInt8] {
        var writer = FontByteWriter()
        for image in images {
            let width = min(max(image.width, 0), maximumImageSide)
            let height = min(max(image.height, 0), maximumImageSide)
            let count = width * height * image.bytesPerPixel
            let fits = image.pixels.count == count
            writer.u16(UInt16(fits ? width : 0))
            writer.u16(UInt16(fits ? height : 0))
            writer.i16(Int16(clamping: image.bearingX))
            writer.i16(Int16(clamping: image.bearingY))
            writer.u8(image.isColor ? 1 : 0)
            if fits {
                writer.bytes.append(contentsOf: image.pixels)
            }
        }
        return writer.bytes
    }

    public static func decodeImages(_ bytes: [UInt8]) throws(FontRecordError) -> [GlyphImage] {
        var reader = FontByteReader(bytes)
        var images: [GlyphImage] = []
        while !reader.isAtEnd {
            let width = Int(try reader.u16())
            let height = Int(try reader.u16())
            let bearingX = Int(try reader.i16())
            let bearingY = Int(try reader.i16())
            let flags = try reader.u8()
            guard width <= maximumImageSide, height <= maximumImageSide else { throw .tooLarge }
            let isColor = flags & 1 != 0
            let pixels = try reader.bytes(width * height * (isColor ? 4 : 1))
            images.append(GlyphImage(width: width, height: height, bearingX: bearingX, bearingY: bearingY,
                                     isColor: isColor, pixels: pixels))
        }
        return images
    }

    // MARK: Outlines: a verb (u8: 0 move, 1 line, 2 quad, 3 cubic, 4 close) and its points as f32 pairs

    public static func encode(_ outline: GlyphOutline) -> [UInt8] {
        var writer = FontByteWriter()
        for element in outline.elements {
            switch element {
            case .move(let point):
                writer.u8(0)
                writer.point(point)
            case .line(let point):
                writer.u8(1)
                writer.point(point)
            case .quad(let control, let to):
                writer.u8(2)
                writer.point(control)
                writer.point(to)
            case .cubic(let control1, let control2, let to):
                writer.u8(3)
                writer.point(control1)
                writer.point(control2)
                writer.point(to)
            case .close:
                writer.u8(4)
            }
        }
        return writer.bytes
    }

    public static func decodeOutline(_ bytes: [UInt8]) throws(FontRecordError) -> GlyphOutline {
        var reader = FontByteReader(bytes)
        var elements: [GlyphOutline.Element] = []
        while !reader.isAtEnd {
            let verb = try reader.u8()
            switch verb {
            case 0: elements.append(.move(try reader.point()))
            case 1: elements.append(.line(try reader.point()))
            case 2: elements.append(.quad(control: try reader.point(), to: try reader.point()))
            case 3: elements.append(.cubic(control1: try reader.point(), control2: try reader.point(), to: try reader.point()))
            case 4: elements.append(.close)
            default: throw .unknownVerb(verb)
            }
        }
        return GlyphOutline(elements)
    }
}

/// Writes little-endian fixed-width values.
public struct FontByteWriter {

    public var bytes: [UInt8] = []

    public init() { }

    public mutating func u8(_ value: UInt8) {
        bytes.append(value)
    }

    public mutating func u16(_ value: UInt16) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    public mutating func i16(_ value: Int16) {
        u16(UInt16(bitPattern: value))
    }

    public mutating func u32(_ value: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    public mutating func float(_ value: Float) {
        u32(value.bitPattern)
    }

    mutating func point(_ point: GlyphOutline.Point) {
        float(point.x)
        float(point.y)
    }
}

/// Reads what `FontByteWriter` writes, refusing to read past the end.
public struct FontByteReader {

    let source: [UInt8]

    public private(set) var offset = 0

    public init(_ bytes: [UInt8]) {
        self.source = bytes
    }

    public var isAtEnd: Bool {
        offset >= source.count
    }

    public mutating func u8() throws(FontRecordError) -> UInt8 {
        guard offset < source.count else { throw .truncated }
        defer { offset += 1 }
        return source[offset]
    }

    public mutating func u16() throws(FontRecordError) -> UInt16 {
        guard source.count - offset >= 2 else { throw .truncated }
        defer { offset += 2 }
        return UInt16(source[offset]) | UInt16(source[offset + 1]) << 8
    }

    public mutating func i16() throws(FontRecordError) -> Int16 {
        Int16(bitPattern: try u16())
    }

    public mutating func u32() throws(FontRecordError) -> UInt32 {
        guard source.count - offset >= 4 else { throw .truncated }
        defer { offset += 4 }
        return UInt32(source[offset]) | UInt32(source[offset + 1]) << 8
            | UInt32(source[offset + 2]) << 16 | UInt32(source[offset + 3]) << 24
    }

    public mutating func float() throws(FontRecordError) -> Float {
        Float(bitPattern: try u32())
    }

    public mutating func bytes(_ count: Int) throws(FontRecordError) -> [UInt8] {
        guard count >= 0, source.count - offset >= count else { throw .truncated }
        defer { offset += count }
        return Array(source[offset ..< offset + count])
    }

    mutating func point() throws(FontRecordError) -> GlyphOutline.Point {
        GlyphOutline.Point(try float(), try float())
    }
}
