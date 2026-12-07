//
//  SpriteAssets.swift
//  DynamicSprite
//

#if hasFeature(Embedded) && !EMBEDDED_NO_CONCURRENCY
import _Concurrency
#endif
import BakedSprites
import DynamicFiles
import SpriteCore
import SpriteGraph

/// The app's baked sprites: its textures, atlases, tile maps and bitmap
/// fonts, by name.
///
/// `Scripts/guest.py bundle` bakes the app's `resources/Sprites` folder
/// with `sprite-bake`. A guest reads files only asynchronously, so the app
/// loads them once, before its first scene, and then looks them up as it
/// likes:
///
/// ```swift
/// try await SpriteAssets.load()
///
/// let ship = Sprite(texture: .named("ship"))
/// let explosion = TextureAtlas.named("explosion")
/// let level = SpriteAssets.shared.tileMap(named: "level")
/// let title = Label(text: "PAUSED", font: .named("pixel"))
/// ```
///
/// - A loose PNG is a texture named for its file, without `.png`.
/// - An atlas is named for its source: `name.atlas`, `name.atlasc`, or an
///   Aseprite `name.json`. ``texture(named:)`` finds its regions too.
/// - A Tiled `name.tmx` is a tile map, which ``tileMap(named:)`` makes a
///   node of.
/// - A BMFont `name.fnt` is a bitmap font, which ``font(named:)`` gives,
///   drawn with no host fonts.
///
/// Textures go in `TextureStore.shared`, from which every `SpriteView`
/// draws.
public final class SpriteAssets {

    /// The assets `load()` reads, and `Texture.named` looks in.
    nonisolated(unsafe) public static let shared = SpriteAssets()

    /// Why the sprites didn't load.
    public enum Error: Swift.Error, Equatable, Sendable {

        /// A file couldn't be read.
        case file(String, FileError)

        /// A PNG didn't decode.
        case image(String, PNGImage.Error)

        /// An index is damaged, or was baked by another version.
        case index(String, BakedFormatError)

        /// An index names a PNG that isn't there.
        case missingImage(index: String, image: String)

        /// An index puts a region outside its image.
        case regionOutside(index: String, region: String)
    }

    /// A tile map's index, and its tiles' textures by ID.
    struct LoadedMap: Sendable {

        var map: BakedTileMap

        var textures: [UInt32: Texture]
    }

    let store: TextureStore

    /// Loose images, by name.
    private var images: [String: Texture] = [:]

    /// Each atlas's pages, by the atlas's name.
    private var atlases: [String: [TextureAtlas]] = [:]

    private var maps: [String: LoadedMap] = [:]

    private var fonts: [String: BitmapFont] = [:]

    public init(store: TextureStore = .shared) {
        self.store = store
    }

    // MARK: Loading

    /// The baked sprites in the app's bundle.
    public static let bundleDirectory = FilePath(.bundle, "Sprites")

    #if !EMBEDDED_NO_CONCURRENCY
    /// Loads the app's sprites into ``shared``.
    public static func load(from directory: FilePath = bundleDirectory) async throws(Error) {
        try await shared.load(from: directory)
    }

    /// Reads every file in `directory` and adds what's baked there.
    public func load(from directory: FilePath) async throws(Error) {
        let names: [String]
        do {
            names = try await FileManager.default.contentsOfDirectory(at: directory)
        } catch {
            throw .file(directory.path, error)
        }
        var files: [String: [UInt8]] = [:]
        for name in names where !name.hasSuffix("/") {
            do {
                files[name] = try await FileManager.default.contents(at: directory / name)
            } catch {
                throw .file(name, error)
            }
        }
        try add(files)
    }
    #endif

    /// Reads every file in `directory` and adds what's baked there, then
    /// calls `completion`, for builds without concurrency.
    public func load(from directory: FilePath = bundleDirectory,
                     completion: @escaping (Result<Void, Error>) -> Void) {
        FileManager.default.contentsOfDirectory(at: directory) { result in
            switch result {
            case let .failure(error):
                completion(.failure(.file(directory.path, error)))
            case let .success(names):
                self.read(names.filter { !$0.hasSuffix("/") }, in: directory, into: [:], completion: completion)
            }
        }
    }

    private func read(_ names: [String], in directory: FilePath, into files: [String: [UInt8]],
                      completion: @escaping (Result<Void, Error>) -> Void) {
        guard let name = names.first else {
            do throws(Error) {
                try add(files)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
            return
        }
        FileManager.default.contents(at: directory / name) { result in
            switch result {
            case let .failure(error):
                completion(.failure(.file(name, error)))
            case let .success(bytes):
                var files = files
                files[name] = bytes
                self.read(Array(names.dropFirst()), in: directory, into: files, completion: completion)
            }
        }
    }

    /// Adds baked files, by name: PNGs, `.spriteatlas`, `.spritemap` and
    /// `.spritefont` indexes. Anything else is passed over.
    ///
    /// Everything is decoded and checked before any texture is made, so a
    /// failure adds nothing.
    public func add(_ files: [String: [UInt8]]) throws(Error) {
        var atlasIndexes: [(name: String, atlas: BakedAtlas)] = []
        var mapIndexes: [(name: String, map: BakedTileMap)] = []
        // Names beside the fonts, not in tuples with them: kept in
        // (String, BakedFont) tuples, the sealed macOS slice built by Swift
        // 6.4.2's Embedded -Osize crashed storing the font, hashing a name
        // made of garbage (Implementation.md, finding 12).
        var fontNames: [String] = []
        var fontIndexes: [BakedFont] = []
        for name in files.keys.sorted() {
            let bytes = files[name]!
            if let stem = Self.stem(of: name, extension: BakedAtlas.fileExtension) {
                do {
                    atlasIndexes.append((stem, try BakedAtlas(baked: bytes)))
                } catch {
                    throw .index(name, error)
                }
            } else if let stem = Self.stem(of: name, extension: BakedTileMap.fileExtension) {
                do {
                    mapIndexes.append((stem, try BakedTileMap(baked: bytes)))
                } catch {
                    throw .index(name, error)
                }
            } else if let stem = Self.stem(of: name, extension: BakedFont.fileExtension) {
                do {
                    fontIndexes.append(try BakedFont(baked: bytes))
                    fontNames.append(stem)
                } catch {
                    throw .index(name, error)
                }
            }
        }

        // Each PNG decoded once, with how the first index to name it filters it.
        var decoded: [String: (pixels: PixelBuffer, filtering: TextureFiltering)] = [:]
        func image(_ image: String, for index: String, filtering: TextureFiltering) throws(Error) -> PixelBuffer {
            if let found = decoded[image] { return found.pixels }
            guard let bytes = files[image] else { throw .missingImage(index: index, image: image) }
            let pixels: PixelBuffer
            do {
                pixels = try PNGImage.decode(bytes)
            } catch {
                throw .image(image, error)
            }
            decoded[image] = (pixels, filtering)
            return pixels
        }
        func check(_ rect: Rect, in pixels: PixelBuffer, index: String, region: String) throws(Error) {
            guard rect.origin.x >= 0, rect.origin.y >= 0,
                  rect.origin.x + rect.size.x <= Float(pixels.width),
                  rect.origin.y + rect.size.y <= Float(pixels.height) else {
                throw .regionOutside(index: index, region: region)
            }
        }
        for (name, atlas) in atlasIndexes {
            let index = name + "." + BakedAtlas.fileExtension
            for page in atlas.pages {
                let pixels = try image(page.image, for: index, filtering: page.filtering)
                for region in page.regions {
                    try check(region.rect, in: pixels, index: index, region: region.name)
                }
            }
        }
        for (name, map) in mapIndexes {
            let index = name + "." + BakedTileMap.fileExtension
            for sheet in map.sheets {
                let pixels = try image(sheet.image, for: index, filtering: .nearest)
                for id in sheet.regions.keys.sorted() {
                    try check(sheet.regions[id]!, in: pixels, index: index, region: "tile \(id)")
                }
            }
        }
        for (name, font) in zip(fontNames, fontIndexes) {
            let index = name + "." + BakedFont.fileExtension
            let pixels = try image(font.image, for: index, filtering: font.filtering)
            for glyph in font.glyphs {
                try check(glyph.rect, in: pixels, index: index, region: "glyph \(glyph.scalar)")
            }
        }
        var loose: [(name: String, pixels: PixelBuffer)] = []
        for name in files.keys.sorted() {
            guard let stem = Self.stem(of: name, extension: "png"), decoded[name] == nil else { continue }
            do {
                loose.append((stem, try PNGImage.decode(files[name]!)))
            } catch {
                throw .image(name, error)
            }
        }

        // Nothing failed: make the textures.
        var textures: [String: Texture] = [:]
        for name in decoded.keys.sorted() {
            let image = decoded[name]!
            textures[name] = store.makeTexture(image.pixels, filtering: image.filtering)
        }
        for (name, pixels) in loose {
            images[name] = store.makeTexture(pixels)
        }
        for (name, atlas) in atlasIndexes {
            atlases[name] = atlas.pages.map { page in
                var regions: [String: Rect] = [:]
                for region in page.regions {
                    regions[region.name] = region.rect
                }
                return TextureAtlas(texture: textures[page.image]!, regions: regions)
            }
        }
        for (name, map) in mapIndexes {
            var tiles: [UInt32: Texture] = [:]
            for sheet in map.sheets {
                let texture = textures[sheet.image]!
                for (id, rect) in sheet.regions {
                    tiles[id] = texture.subtexture(in: rect)
                }
            }
            maps[name] = LoadedMap(map: map, textures: tiles)
        }
        for (name, font) in zip(fontNames, fontIndexes) {
            fonts[name] = Self.bitmapFont(font, texture: textures[font.image]!)
        }
    }

    /// A baked font's glyphs, metrics and kerning, as `Label` draws them.
    static func bitmapFont(_ font: BakedFont, texture: Texture) -> BitmapFont {
        var glyphs: [Character: BitmapFont.Glyph] = [:]
        for glyph in font.glyphs {
            guard let scalar = Unicode.Scalar(glyph.scalar) else { continue }
            glyphs[Character(scalar)] = BitmapFont.Glyph(region: glyph.rect, offset: glyph.offset, advance: glyph.advance)
        }
        var kerning: [BitmapFont.KerningPair: Float] = [:]
        for pair in font.kernings {
            guard let first = Unicode.Scalar(pair.first), let second = Unicode.Scalar(pair.second) else { continue }
            kerning[BitmapFont.KerningPair(Character(first), Character(second))] = pair.amount
        }
        return BitmapFont(texture: texture, glyphs: glyphs, lineHeight: font.lineHeight, baseline: font.base,
                          size: font.size, kerning: kerning)
    }

    /// The name without `.ext`, if it ends so.
    static func stem(of name: String, extension ext: String) -> String? {
        let suffix = "." + ext
        guard name.utf8.count > suffix.utf8.count, name.hasSuffix(suffix) else { return nil }
        return String(name.dropLast(suffix.count))
    }

    // MARK: Lookups

    /// The loose image of that name, or else the first region of that name
    /// in the atlases, taken by their names in order.
    public func texture(named name: String) -> Texture? {
        if let image = images[name] { return image }
        for atlas in atlases.keys.sorted() {
            for page in atlases[atlas]! {
                if let texture = page[name] { return texture }
            }
        }
        return nil
    }

    /// An atlas's pages: one, unless its regions didn't fit in one texture.
    public func atlas(named name: String) -> [TextureAtlas]? {
        atlases[name]
    }

    /// A new node of the map: a `TileMap` child for each layer, named for
    /// it, with its opacity, visibility and offset, and stacked in order.
    /// Its bottom left is at the node's origin.
    ///
    /// In host builds it runs on the main actor, where nodes are.
    public func tileMap(named name: String) -> Node? {
        guard let loaded = maps[name] else { return nil }
        return onSceneActor {
            let map = loaded.map
            let tileSet = TileSet(textures: loaded.textures)
            let root = Node()
            for (index, layer) in map.layers.enumerated() {
                let node = TileMap(tileSet: tileSet, columns: map.columns, rows: map.rows, tileSize: map.tileSize)
                node.name = layer.name
                node.alpha = layer.opacity
                node.isHidden = layer.isHidden
                node.position = layer.offset
                node.zPosition = Float(index)
                // Tiled's rows run from the top; a TileMap's from the bottom.
                for (cell, tile) in layer.tiles.enumerated() where tile != nil {
                    node[cell % map.columns, map.rows - 1 - cell / map.columns] = tile
                }
                root.addChild(node)
            }
            return root
        }
    }

    /// A bitmap font, baked from a BMFont file.
    public func font(named name: String) -> BitmapFont? {
        fonts[name]
    }

    /// The names of the loose images, the atlases, the tile maps and the
    /// fonts.
    public var imageNames: [String] { images.keys.sorted() }

    public var atlasNames: [String] { atlases.keys.sorted() }

    public var tileMapNames: [String] { maps.keys.sorted() }

    public var fontNames: [String] { fonts.keys.sorted() }
}

public extension Texture {

    /// A texture from the loaded sprites (`SpriteAssets.load()`): a loose
    /// image, or else an atlas region. A missing name stops the app with it.
    static func named(_ name: String) -> Texture {
        guard let texture = SpriteAssets.shared.texture(named: name) else {
            fatalError("No sprite texture named \(name): were the sprites loaded?")
        }
        return texture
    }
}

public extension TextureAtlas {

    /// An atlas from the loaded sprites (`SpriteAssets.load()`) that fits
    /// in one texture. A missing name stops the app with it, as does an
    /// atlas of several pages, which `SpriteAssets.shared.atlas(named:)`
    /// gives.
    static func named(_ name: String) -> TextureAtlas {
        guard let pages = SpriteAssets.shared.atlas(named: name) else {
            fatalError("No sprite atlas named \(name): were the sprites loaded?")
        }
        guard pages.count == 1 else {
            fatalError("The sprite atlas \(name) has several pages: use SpriteAssets.shared.atlas(named:)")
        }
        return pages[0]
    }
}

public extension BitmapFont {

    /// A bitmap font from the loaded sprites (`SpriteAssets.load()`), baked
    /// from a BMFont file. A missing name stops the app with it.
    static func named(_ name: String) -> BitmapFont {
        guard let font = SpriteAssets.shared.font(named: name) else {
            fatalError("No sprite font named \(name): were the sprites loaded?")
        }
        return font
    }
}
