//
//  TextureStore.swift
//  DynamicSprite
//

import SpriteCore
import SpriteGLSL

/// The guest's textures, apart from any GL context: it hands out each
/// texture's `TextureID` and keeps its pixels, so a texture can be made
/// before any view shows a scene, and uploaded again when a surface's
/// context is lost.
///
/// `GLES2SpriteBackend` makes, updates and destroys textures here, and
/// uploads each to its context the first time a frame draws it, or again
/// after it changed.
public final class TextureStore {

    /// The store every `SpriteView` draws from.
    nonisolated(unsafe) public static let shared = TextureStore()

    /// A texture as the GL side uploads it.
    struct Entry {

        /// Premultiplied, bottom row first, as SpriteGLSL's shaders sample.
        var pixels: PixelBuffer

        var filtering: TextureFiltering

        /// Counts up each time the pixels change.
        var version: Int
    }

    /// A texture that isn't in the store, or new pixels of another size.
    public struct Error: Swift.Error, Equatable, Sendable {

        public let texture: TextureID

        public init(texture: TextureID) {
            self.texture = texture
        }
    }

    private(set) var entries: [TextureID: Entry] = [:]

    private var nextID: UInt32 = 1

    /// Counts up each time a texture is destroyed, so a backend knows when to
    /// look for copies it no longer needs.
    private(set) var destroyedCount = 0

    public init() { }

    /// The number of textures the store holds.
    public var count: Int { entries.count }

    /// Keeps straight-alpha RGBA pixels and returns a texture covering them.
    public func makeTexture(_ pixels: PixelBuffer, filtering: TextureFiltering = .linear) -> Texture {
        let id = TextureID(rawValue: nextID)
        nextID += 1
        entries[id] = Entry(pixels: SpriteShaderSource.shaderPixels(pixels), filtering: filtering, version: 0)
        return Texture(id: id, textureSize: Vector2(Float(pixels.width), Float(pixels.height)))
    }

    /// Replaces a texture's pixels with ones of the same size.
    public func updateTexture(_ texture: Texture, with pixels: PixelBuffer) throws(Error) {
        guard var entry = entries[texture.id], entry.pixels.width == pixels.width,
              entry.pixels.height == pixels.height else {
            throw Error(texture: texture.id)
        }
        entry.pixels = SpriteShaderSource.shaderPixels(pixels)
        entry.version += 1
        entries[texture.id] = entry
    }

    /// Forgets a texture. Backends delete their copies in their next frame.
    public func destroyTexture(_ texture: Texture) {
        guard entries.removeValue(forKey: texture.id) != nil else { return }
        destroyedCount += 1
    }

    /// Whether the store holds the texture.
    public func contains(_ id: TextureID) -> Bool {
        entries[id] != nil
    }
}
