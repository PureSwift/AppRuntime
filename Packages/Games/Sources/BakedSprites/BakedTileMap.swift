//
//  BakedTileMap.swift
//  BakedSprites
//

import SpriteCore
import SpriteGraph

/// A Tiled map as `sprite-bake` writes it: a `.spritemap` index next to a
/// PNG for each of its tile sheets.
///
/// The index, little-endian:
///
/// ```
/// "SPMP"  u16 version  u16 reserved
/// u32 columns   u32 rows   f32 tile width, height
/// u32 sheet count, then each sheet:
///     string image file name
///     u32 region count, then each region: u32 tile ID   f32 x, y, width, height
/// u32 layer count, then each layer:
///     string name   f32 opacity   u8 hidden   f32 offset x, y
///     columns × rows u32 tiles, a row at a time from the top
/// ```
///
/// A tile is 0 for none, or its ID with Tiled's flip flags: horizontal
/// `0x8000_0000`, vertical `0x4000_0000`, diagonal `0x2000_0000`.
public struct BakedTileMap: Equatable, Sendable {

    public static let magic: [UInt8] = Array("SPMP".utf8)

    public static let version: UInt16 = 1

    /// The index's file extension.
    public static let fileExtension = "spritemap"

    public struct Sheet: Equatable, Sendable {

        /// The sheet's PNG, next to the index.
        public var image: String

        /// Each tile ID's pixels in the sheet, from its top left.
        public var regions: [UInt32: Rect]

        public init(image: String, regions: [UInt32: Rect]) {
            self.image = image
            self.regions = regions
        }
    }

    public struct Layer: Equatable, Sendable {

        public var name: String

        /// Row by row from the top, as Tiled stores them.
        public var tiles: [Tile?]

        public var opacity: Float

        public var isHidden: Bool

        public var offset: Vector2

        public init(name: String, tiles: [Tile?], opacity: Float = 1, isHidden: Bool = false, offset: Vector2 = .zero) {
            self.name = name
            self.tiles = tiles
            self.opacity = opacity
            self.isHidden = isHidden
            self.offset = offset
        }
    }

    public var columns: Int

    public var rows: Int

    public var tileSize: Vector2

    public var sheets: [Sheet]

    public var layers: [Layer]

    public init(columns: Int, rows: Int, tileSize: Vector2, sheets: [Sheet], layers: [Layer]) {
        precondition(layers.allSatisfy { $0.tiles.count == columns * rows })
        self.columns = columns
        self.rows = rows
        self.tileSize = tileSize
        self.sheets = sheets
        self.layers = layers
    }

    static let flipHorizontally: UInt32 = 0x8000_0000
    static let flipVertically: UInt32 = 0x4000_0000
    static let flipDiagonally: UInt32 = 0x2000_0000
    static let flags = flipHorizontally | flipVertically | flipDiagonally

    /// A tile as the file holds it.
    public static func bakedValue(of tile: Tile?) -> UInt32 {
        guard let tile else { return 0 }
        precondition(tile.id != 0 && tile.id & flags == 0, "A tile ID must be 1 to 0x1FFF_FFFF")
        var value = tile.id
        if tile.flipHorizontally { value |= flipHorizontally }
        if tile.flipVertically { value |= flipVertically }
        if tile.flipDiagonally { value |= flipDiagonally }
        return value
    }

    /// The tile a value in the file stands for.
    public static func tile(bakedValue value: UInt32) throws(BakedFormatError) -> Tile? {
        guard value != 0 else { return nil }
        let id = value & ~flags
        guard id != 0 else { throw .invalidValue }
        return Tile(id: id,
                    flipHorizontally: value & flipHorizontally != 0,
                    flipVertically: value & flipVertically != 0,
                    flipDiagonally: value & flipDiagonally != 0)
    }

    public func encoded() -> [UInt8] {
        var writer = BakedWriter(magic: Self.magic, version: Self.version)
        writer.write(count: columns)
        writer.write(count: rows)
        writer.write(tileSize)
        writer.write(count: sheets.count)
        for sheet in sheets {
            writer.write(sheet.image)
            writer.write(count: sheet.regions.count)
            // Sorted, so a bake of the same map is the same bytes.
            for id in sheet.regions.keys.sorted() {
                writer.write(id)
                writer.write(sheet.regions[id]!)
            }
        }
        writer.write(count: layers.count)
        for layer in layers {
            writer.write(layer.name)
            writer.write(layer.opacity)
            writer.write(layer.isHidden)
            writer.write(layer.offset)
            for tile in layer.tiles {
                writer.write(Self.bakedValue(of: tile))
            }
        }
        return writer.bytes
    }

    public init(baked bytes: [UInt8]) throws(BakedFormatError) {
        var reader = try BakedReader(bytes, magic: Self.magic, version: Self.version)
        let columns = try reader.readInt(), rows = try reader.readInt()
        let (cells, overflow) = columns.multipliedReportingOverflow(by: rows)
        guard columns > 0, rows > 0, !overflow else { throw .invalidValue }
        let tileSize = try reader.readVector()
        guard tileSize.x > 0, tileSize.y > 0 else { throw .invalidValue }
        // An empty name and no regions.
        let sheetCount = try reader.readCount(elementSize: 8)
        var sheets: [Sheet] = []
        for _ in 0 ..< sheetCount {
            let image = try reader.readString()
            let regionCount = try reader.readCount(elementSize: 20)
            var regions: [UInt32: Rect] = [:]
            for _ in 0 ..< regionCount {
                let id = try reader.readUInt32()
                guard id != 0, id & Self.flags == 0 else { throw .invalidValue }
                regions[id] = try reader.readRect()
            }
            sheets.append(Sheet(image: image, regions: regions))
        }
        // An empty name, opacity, hidden, offset, and the tiles.
        let (layerSize, layerOverflow) = cells.multipliedReportingOverflow(by: 4)
        guard !layerOverflow else { throw .truncated }
        let (layerBytes, sumOverflow) = layerSize.addingReportingOverflow(17)
        guard !sumOverflow else { throw .truncated }
        let layerCount = try reader.readCount(elementSize: layerBytes)
        var layers: [Layer] = []
        for _ in 0 ..< layerCount {
            let name = try reader.readString()
            let opacity = try reader.readFloat()
            let isHidden = try reader.readBool()
            let offset = try reader.readVector()
            guard reader.remaining >= layerSize else { throw .truncated }
            var tiles: [Tile?] = []
            tiles.reserveCapacity(cells)
            for _ in 0 ..< cells {
                tiles.append(try Self.tile(bakedValue: reader.readUInt32()))
            }
            layers.append(Layer(name: name, tiles: tiles, opacity: opacity, isHidden: isHidden, offset: offset))
        }
        try reader.finish()
        self.init(columns: columns, rows: rows, tileSize: tileSize, sheets: sheets, layers: layers)
    }
}
