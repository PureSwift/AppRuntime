import Foundation
import Testing
import BakedSprites
import SpriteCore
import SpriteFormats
import SpriteGLSL
import SpriteGraph
@testable import DynamicSprite
@testable import SpriteBaking

/// Fixtures baked with `SpriteBaker` and loaded as a guest loads them,
/// against what swift-sprite's decoders make of the sources directly.
@Suite struct SpriteAssetsTests {

    static func sprites() throws -> URL {
        try #require(Bundle.module.url(forResource: "Fixtures/Sprites", withExtension: nil))
    }

    static func baked() async throws -> [String: [UInt8]] {
        try await SpriteBaker.bake(directory: sprites())
    }

    /// A region's pixels, cut from an image.
    static func crop(_ image: PixelBuffer, _ rect: Rect) -> PixelBuffer {
        let x = Int(rect.origin.x), y = Int(rect.origin.y)
        let width = Int(rect.size.x), height = Int(rect.size.y)
        var pixels: [UInt8] = []
        for row in y ..< y + height {
            let start = (row * image.width + x) * 4
            pixels += image.pixels[start ..< start + width * 4]
        }
        return PixelBuffer(width: width, height: height, pixels: pixels)
    }

    @Test func bakesEachKindOfSource() async throws {
        let files = try await Self.baked()
        #expect(files.keys.sorted() == [
            "coin.png",
            "glyphs.page0.png", "glyphs.spriteatlas",
            "hero.page0.png", "hero.spriteatlas",
            "level.sheet0.png", "level.spritemap",
            "ships.page0.png", "ships.spriteatlas",
        ])
        // Loose PNGs are copied as they are.
        #expect(files["coin.png"] == (try [UInt8](Data(contentsOf: Self.sprites().appending(path: "coin.png")))))
    }

    @Test(arguments: ["ships", "glyphs", "hero"])
    func atlasRegionsMatchTheSource(_ name: String) async throws {
        let sprites = try Self.sprites()
        let decoded: DecodedAtlas
        switch name {
        case "ships": decoded = try await SpriteKitAtlas.decode(at: sprites.appending(path: "ships.atlas"))
        case "glyphs": decoded = try await TextAtlas.decode(at: sprites.appending(path: "glyphs.atlas"))
        default: decoded = try await AsepriteSheet.decode(at: sprites.appending(path: "hero.json")).atlas
        }
        let recorder = RecordingBackend()
        let direct = try decoded.makeTextureAtlases(backend: recorder)

        let files = try await Self.baked()
        let baked = try BakedAtlas(baked: #require(files["\(name).spriteatlas"]))
        #expect(baked.pages.count == direct.count)
        for (page, atlas) in zip(baked.pages, direct) {
            let (expected, filtering) = try recorder.texture(atlas.texture.id)
            #expect(page.filtering == filtering)
            let image = try PNGImage.decode(#require(files[page.image]))
            #expect(image == expected)
            #expect(Set(page.regions.map(\.name)) == Set(atlas.regions.keys))
            for region in page.regions {
                #expect(Self.crop(image, region.rect) == Self.crop(expected, atlas.regions[region.name]!))
            }
        }
    }

    @Test func loadsIntoTheStore() async throws {
        let files = try await Self.baked()
        let store = TextureStore()
        let assets = SpriteAssets(store: store)
        try assets.add(files)

        #expect(assets.imageNames == ["coin"])
        #expect(assets.atlasNames == ["glyphs", "hero", "ships"])
        #expect(assets.tileMapNames == ["level"])
        // A texture for each PNG.
        #expect(store.count == 5)

        let coin = try #require(assets.texture(named: "coin"))
        let coinPixels = try PNGImage.decode(#require(files["coin.png"]))
        #expect(store.entries[coin.id]?.pixels == SpriteShaderSource.shaderPixels(coinPixels))
        #expect(store.entries[coin.id]?.filtering == .linear)
        #expect(coin.size == coinPixels.size)

        // Atlas regions, found by name, with the page's filtering.
        let glyphs = try BakedAtlas(baked: #require(files["glyphs.spriteatlas"]))
        let arrow = try #require(assets.texture(named: "arrow"))
        #expect(arrow.region == glyphs.pages[0].regions.first { $0.name == "arrow" }?.rect)
        #expect(store.entries[arrow.id]?.filtering == glyphs.pages[0].filtering)
        #expect(assets.atlas(named: "glyphs")?.first?["arrow"] == arrow)

        #expect(assets.texture(named: "missing") == nil)
        #expect(assets.atlas(named: "coin") == nil)
    }

    @MainActor @Test func tileMapsMatchTheSource() async throws {
        let sprites = try Self.sprites()
        let direct = try TiledMap.decode(Data(contentsOf: sprites.appending(path: "level.tmx")), relativeTo: sprites)
        let expected = try direct.makeNode(backend: RecordingBackend())

        let assets = SpriteAssets(store: TextureStore())
        try await assets.add(Self.baked())
        let node = try #require(assets.tileMap(named: "level"))

        #expect(node.children.count == expected.children.count)
        for (layer, reference) in zip(node.children, expected.children) {
            let map = try #require(layer as? TileMap), want = try #require(reference as? TileMap)
            #expect(map.name == want.name)
            #expect(map.alpha == want.alpha)
            #expect(map.isHidden == want.isHidden)
            #expect(map.position == want.position)
            #expect(map.zPosition == want.zPosition)
            #expect(map.tileSize == want.tileSize)
            for column in 0 ..< direct.columns {
                for row in 0 ..< direct.rows {
                    #expect(map[column, row] == want[column, row])
                }
            }
            #expect(Set(map.tileSet.textures.keys) == Set(want.tileSet.textures.keys))
            for (id, texture) in map.tileSet.textures {
                #expect(texture.region == want.tileSet.textures[id]?.region)
            }
        }
        // A new node each time.
        #expect(assets.tileMap(named: "level") !== node)
        #expect(assets.tileMap(named: "missing") == nil)
    }

    @Test func aFailureAddsNothing() async throws {
        var files = try await Self.baked()
        files["glyphs.page0.png"] = nil
        let store = TextureStore()
        let assets = SpriteAssets(store: store)
        #expect(throws: SpriteAssets.Error.missingImage(index: "glyphs.spriteatlas", image: "glyphs.page0.png")) {
            try assets.add(files)
        }
        #expect(store.count == 0)
        #expect(assets.imageNames.isEmpty && assets.atlasNames.isEmpty)
    }

    @Test func reportsWhatsWrong() async throws {
        let files = try await Self.baked()
        let assets = SpriteAssets(store: TextureStore())

        var damaged = files
        damaged["hero.spriteatlas"]!.removeLast()
        #expect(throws: SpriteAssets.Error.index("hero.spriteatlas", .truncated)) { try assets.add(damaged) }

        var garbled = files
        garbled["coin.png"] = [1, 2, 3]
        #expect(throws: SpriteAssets.Error.image("coin.png", .invalidSignature)) { try assets.add(garbled) }

        var outside = try BakedAtlas(baked: files["hero.spriteatlas"]!)
        outside.pages[0].regions[0].rect.origin.x = 1000
        var moved = files
        moved["hero.spriteatlas"] = outside.encoded()
        #expect(throws: SpriteAssets.Error.regionOutside(index: "hero.spriteatlas", region: outside.pages[0].regions[0].name)) {
            try assets.add(moved)
        }
    }

    @Test func namesLoseOnlyTheirExtension() {
        #expect(SpriteAssets.stem(of: "ship.png", extension: "png") == "ship")
        #expect(SpriteAssets.stem(of: "a.b.spriteatlas", extension: "spriteatlas") == "a.b")
        #expect(SpriteAssets.stem(of: ".png", extension: "png") == nil)
        #expect(SpriteAssets.stem(of: "ship.pngx", extension: "png") == nil)
    }
}
