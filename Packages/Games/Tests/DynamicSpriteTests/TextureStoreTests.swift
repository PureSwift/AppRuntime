import Testing
import SpriteCore
@testable import DynamicSprite

@Suite struct TextureStoreTests {

    @Test func texturesGetTheirOwnIDsAndSizes() {
        let store = TextureStore()
        let first = store.makeTexture(PixelBuffer(width: 2, height: 3), filtering: .nearest)
        let second = store.makeTexture(PixelBuffer(width: 4, height: 4))
        #expect(first.id != second.id)
        #expect(first.id != .none && first.id.layerIndex == nil)
        #expect(first.size == Vector2(2, 3))
        #expect(store.count == 2)
        #expect(store.entries[first.id]?.filtering == .nearest)
    }

    @Test func pixelsAreKeptAsShadersSampleThem() {
        let store = TextureStore()
        // Half-transparent red over opaque green: premultiplied, bottom row first.
        let texture = store.makeTexture(PixelBuffer(width: 1, height: 2, pixels: [255, 0, 0, 128, 0, 255, 0, 255]))
        #expect(store.entries[texture.id]?.pixels.pixels == [0, 255, 0, 255, 128, 0, 0, 128])
    }

    @Test func updatesKeepTheSizeAndCountVersions() throws {
        let store = TextureStore()
        let texture = store.makeTexture(PixelBuffer(width: 1, height: 1))
        try store.updateTexture(texture, with: PixelBuffer(width: 1, height: 1, fill: .white))
        #expect(store.entries[texture.id]?.version == 1)
        #expect(throws: TextureStore.Error(texture: texture.id)) {
            try store.updateTexture(texture, with: PixelBuffer(width: 2, height: 1))
        }
    }

    @Test func destroyingCounts() {
        let store = TextureStore()
        let texture = store.makeTexture(PixelBuffer(width: 1, height: 1))
        store.destroyTexture(texture)
        store.destroyTexture(texture)
        #expect(!store.contains(texture.id))
        #expect(store.destroyedCount == 1)
    }
}
