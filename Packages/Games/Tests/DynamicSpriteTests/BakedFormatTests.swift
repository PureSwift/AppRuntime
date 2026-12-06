import Testing
import SpriteCore
import SpriteGraph
@testable import BakedSprites

@Suite struct BakedFormatTests {

    static let atlas = BakedAtlas(pages: [
        BakedAtlas.Page(image: "ships.page0.png", filtering: .linear, regions: [
            BakedAtlas.Region(name: "ship", rect: Rect(x: 1, y: 2, width: 30, height: 20)),
            BakedAtlas.Region(name: "ünïcode 🚀", rect: Rect(x: 32, y: 0, width: 8, height: 8)),
        ]),
        BakedAtlas.Page(image: "ships.page1.png", filtering: .nearest, regions: []),
    ])

    static let map = BakedTileMap(
        columns: 3, rows: 2, tileSize: Vector2(16, 12),
        sheets: [BakedTileMap.Sheet(image: "level.sheet0.png", regions: [
            1: Rect(x: 0, y: 0, width: 16, height: 12),
            7: Rect(x: 16, y: 0, width: 16, height: 12),
        ])],
        layers: [
            BakedTileMap.Layer(name: "Ground", tiles: [
                Tile(id: 1), nil, Tile(id: 7, flipHorizontally: true),
                Tile(id: 7, flipVertically: true, flipDiagonally: true), Tile(id: 1), nil,
            ]),
            BakedTileMap.Layer(name: "Top", tiles: [nil, nil, nil, nil, Tile(id: 1), nil],
                               opacity: 0.5, isHidden: true, offset: Vector2(2, -3)),
        ]
    )

    @Test func atlasesRoundTrip() throws {
        #expect(try BakedAtlas(baked: Self.atlas.encoded()) == Self.atlas)
    }

    @Test func tileMapsRoundTrip() throws {
        #expect(try BakedTileMap(baked: Self.map.encoded()) == Self.map)
    }

    @Test func encodingIsStable() {
        #expect(Self.map.encoded() == Self.map.encoded())
        let bytes = Self.atlas.encoded()
        #expect(Array(bytes.prefix(8)) == [0x53, 0x50, 0x41, 0x54, 1, 0, 0, 0])
    }

    @Test func tilesKeepTiledsFlags() throws {
        let tile = Tile(id: 5, flipHorizontally: true, flipVertically: false, flipDiagonally: true)
        #expect(BakedTileMap.bakedValue(of: tile) == 0xA000_0005)
        #expect(try BakedTileMap.tile(bakedValue: 0xA000_0005) == tile)
        #expect(try BakedTileMap.tile(bakedValue: 0) == nil)
        // Flags with no tile.
        #expect(throws: BakedFormatError.invalidValue) { try BakedTileMap.tile(bakedValue: 0x8000_0000) }
    }

    @Test func everyTruncationFails() {
        for bytes in [Self.atlas.encoded(), Self.map.encoded()] {
            for length in 0 ..< bytes.count {
                let short = Array(bytes.prefix(length))
                #expect(throws: (any Error).self) { try BakedAtlas(baked: short) }
                #expect(throws: (any Error).self) { try BakedTileMap(baked: short) }
            }
        }
    }

    @Test func checksTheHeader() {
        var bytes = Self.atlas.encoded()
        #expect(throws: BakedFormatError.wrongMagic) { try BakedTileMap(baked: bytes) }
        bytes[4] = 9
        #expect(throws: BakedFormatError.unsupportedVersion(9)) { try BakedAtlas(baked: bytes) }
    }

    @Test func rejectsTrailingBytes() {
        #expect(throws: BakedFormatError.trailingBytes) { try BakedAtlas(baked: Self.atlas.encoded() + [0]) }
    }

    @Test func aHugeCountIsTruncationNotAnAllocation() {
        var writer = BakedWriter(magic: BakedAtlas.magic, version: BakedAtlas.version)
        writer.write(UInt32.max)
        #expect(throws: BakedFormatError.truncated) { try BakedAtlas(baked: writer.bytes) }
    }

    @Test func rejectsBadValues() {
        // A name that isn't UTF-8.
        var writer = BakedWriter(magic: BakedAtlas.magic, version: BakedAtlas.version)
        writer.write(UInt32(1))
        writer.write(UInt32(2))
        writer.write(UInt8(0xC3))
        writer.write(UInt8(0x28))
        writer.write(UInt8(1))
        writer.write(UInt32(0))
        #expect(throws: BakedFormatError.invalidText) { try BakedAtlas(baked: writer.bytes) }

        // A filtering that isn't one, and a negative size.
        var atlas = Self.atlas.encoded()
        let filtering = 8 + 4 + 4 + "ships.page0.png".utf8.count
        atlas[filtering] = 2
        #expect(throws: BakedFormatError.invalidValue) { try BakedAtlas(baked: atlas) }
        var negative = Self.atlas
        negative.pages[0].regions[0].rect.size.x = -1
        #expect(throws: BakedFormatError.invalidValue) { try BakedAtlas(baked: negative.encoded()) }

        // A tile size that isn't a number.
        var map = Self.map
        map.tileSize.x = .nan
        #expect(throws: BakedFormatError.invalidValue) { try BakedTileMap(baked: map.encoded()) }
    }
}
