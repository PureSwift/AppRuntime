//
//  BakedAtlas.swift
//  BakedSprites
//

import SpriteCore

/// A texture atlas as `sprite-bake` writes it: a `.spriteatlas` index next
/// to a PNG for each page. Regions are already untrimmed and upright, so a
/// guest only cuts them out of the page.
///
/// The index, little-endian:
///
/// ```
/// "SPAT"  u16 version  u16 reserved
/// u32 page count, then each page:
///     string image file name   u8 filtering (0 nearest, 1 linear)
///     u32 region count, then each region:
///         string name   f32 x, y, width, height (pixels, from the top left)
/// ```
///
/// A string is a `u32` byte count and its UTF-8.
public struct BakedAtlas: Equatable, Sendable {

    public static let magic: [UInt8] = Array("SPAT".utf8)

    public static let version: UInt16 = 1

    /// The index's file extension.
    public static let fileExtension = "spriteatlas"

    public struct Region: Equatable, Sendable {

        public var name: String

        /// Pixels in the page, from its top left.
        public var rect: Rect

        public init(name: String, rect: Rect) {
            self.name = name
            self.rect = rect
        }
    }

    public struct Page: Equatable, Sendable {

        /// The page's PNG, next to the index.
        public var image: String

        public var filtering: TextureFiltering

        public var regions: [Region]

        public init(image: String, filtering: TextureFiltering, regions: [Region]) {
            self.image = image
            self.filtering = filtering
            self.regions = regions
        }
    }

    public var pages: [Page]

    public init(pages: [Page]) {
        self.pages = pages
    }

    public func encoded() -> [UInt8] {
        var writer = BakedWriter(magic: Self.magic, version: Self.version)
        writer.write(count: pages.count)
        for page in pages {
            writer.write(page.image)
            writer.write(page.filtering.bakedValue)
            writer.write(count: page.regions.count)
            for region in page.regions {
                writer.write(region.name)
                writer.write(region.rect)
            }
        }
        return writer.bytes
    }

    public init(baked bytes: [UInt8]) throws(BakedFormatError) {
        var reader = try BakedReader(bytes, magic: Self.magic, version: Self.version)
        // An empty name and filtering, and no regions.
        let pageCount = try reader.readCount(elementSize: 9)
        var pages: [Page] = []
        for _ in 0 ..< pageCount {
            let image = try reader.readString()
            let filtering = try TextureFiltering(bakedValue: reader.readUInt8())
            // An empty name and a rect.
            let regionCount = try reader.readCount(elementSize: 20)
            var regions: [Region] = []
            for _ in 0 ..< regionCount {
                let name = try reader.readString()
                regions.append(Region(name: name, rect: try reader.readRect()))
            }
            pages.append(Page(image: image, filtering: filtering, regions: regions))
        }
        try reader.finish()
        self.pages = pages
    }
}

extension TextureFiltering {

    var bakedValue: UInt8 {
        switch self {
        case .nearest: return 0
        case .linear: return 1
        }
    }

    init(bakedValue: UInt8) throws(BakedFormatError) {
        switch bakedValue {
        case 0: self = .nearest
        case 1: self = .linear
        default: throw .invalidValue
        }
    }
}

extension BakedWriter {

    mutating func write(_ rect: Rect) {
        write(rect.origin.x)
        write(rect.origin.y)
        write(rect.size.x)
        write(rect.size.y)
    }

    mutating func write(_ vector: Vector2) {
        write(vector.x)
        write(vector.y)
    }
}

extension BakedReader {

    /// A rect with no negative size.
    mutating func readRect() throws(BakedFormatError) -> Rect {
        let x = try readFloat(), y = try readFloat()
        let width = try readFloat(), height = try readFloat()
        guard width >= 0, height >= 0 else { throw .invalidValue }
        return Rect(x: x, y: y, width: width, height: height)
    }

    mutating func readVector() throws(BakedFormatError) -> Vector2 {
        let x = try readFloat()
        return Vector2(x, try readFloat())
    }
}
