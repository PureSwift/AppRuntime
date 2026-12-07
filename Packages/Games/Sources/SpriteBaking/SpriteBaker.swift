//
//  SpriteBaker.swift
//  SpriteBaking
//

import BakedSprites
import Foundation
import SpriteCore
import SpriteFormats
import SpriteScene

/// Bakes an app's `Sprites` folder for a guest, on the build machine.
///
/// A guest has no XML or JSON parser, nor time to pack atlases at launch,
/// so the folder's sources become PNGs and small binary indexes that
/// `SpriteAssets.load()` reads as they are:
///
/// | Source | Baked |
/// |---|---|
/// | `name.atlas/` or `name.atlasc/` (SpriteKit) | `name.spriteatlas`, `name.page0.png`… |
/// | `name.atlas` (libGDX text) | `name.spriteatlas`, `name.page0.png`… |
/// | `name.json` (Aseprite) | `name.spriteatlas`, `name.page0.png` |
/// | `name.tmx` (Tiled) | `name.spritemap`, `name.sheet0.png`… |
/// | `name.fnt` (BMFont: text, XML or binary) | `name.spritefont`, `name.font.png` |
/// | `name.png` | `name.png`, as it is |
/// | `name.sks` (SpriteKit scene or node) | `name.spritescene`, `name.image0.png`… |
/// | `name.sks` (SpriteKit tile sets) | `name.spritetileset`, `name.image0.png`… |
/// | `name.sks` (SpriteKit action library) | `name.spriteactions`, `name.image0.png`… |
///
/// Atlas regions come out untrimmed and upright: what `DecodedAtlas`
/// repacks is what's baked. A font's pages become one image. A PNG one of the
/// sources draws from, such as an Aseprite sheet's image or a font's page, is
/// baked with it and not copied. Other files, and
/// folders other than atlases, are left out, though a source may read them.
///
/// A `.sks` keeps what swift-sprite's `SpriteScene` reads of it. Images it
/// holds become PNGs beside it, the `.fsh` shader files it names are put in
/// it, and every image, atlas region, referenced scene and named tile set it
/// uses must be in the folder: the bake fails naming the one that isn't.
public enum SpriteBaker {

    public struct Failure: Error, CustomStringConvertible {

        public let description: String

        init(_ description: String) {
            self.description = description
        }
    }

    /// The baked files, by name.
    public static func bake(directory: URL) async throws -> [String: [UInt8]] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        var output: [String: [UInt8]] = [:]
        var drawnFrom: Set<String> = []
        var loose: [String] = []
        var scenes: [String] = []
        // Each atlas's region names, by the atlas's name.
        var atlasRegions: [String: Set<String>] = [:]

        func add(_ name: String, _ bytes: [UInt8]) throws {
            guard output.updateValue(bytes, forKey: name) == nil else {
                throw Failure("Two sources bake to \(name)")
            }
        }

        for name in names where !name.hasPrefix(".") {
            let url = directory.appending(path: name)
            let stem = (name as NSString).deletingPathExtension
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            switch ((name as NSString).pathExtension.lowercased(), isDirectory.boolValue) {
            case ("atlas", true), ("atlasc", true):
                let decoded = try await SpriteKitAtlas.decode(at: url)
                atlasRegions[stem] = try bakeAtlas(decoded, named: stem, into: add)
            case ("atlas", false):
                let document = try TextAtlas.parse(String(decoding: Data(contentsOf: url), as: UTF8.self))
                drawnFrom.formUnion(document.pages.map(\.imageName))
                atlasRegions[stem] = try bakeAtlas(try await TextAtlas.decode(at: url), named: stem, into: add)
            case ("json", false):
                let (sheet, decoded) = try await AsepriteSheet.decode(at: url)
                drawnFrom.insert(sheet.imageName)
                atlasRegions[stem] = try bakeAtlas(decoded, named: stem, into: add)
            case ("tmx", false):
                var read: [URL] = []
                let map = try TiledMap.decode(Data(contentsOf: url), relativeTo: directory) { resource in
                    read.append(resource)
                    return try Data(contentsOf: resource)
                }
                for resource in read where samePlace(resource.deletingLastPathComponent(), directory) {
                    drawnFrom.insert(resource.lastPathComponent)
                }
                try bakeMap(map, named: stem, into: add)
            case ("fnt", false):
                let font = try BMFont.decode(at: url)
                for page in font.document.pages where !page.contains("/") {
                    drawnFrom.insert(page)
                }
                try bakeFont(font, named: stem, into: add)
            case ("png", false):
                loose.append(name)
            case ("sks", false):
                scenes.append(name)
            default:
                continue
            }
        }
        for name in loose where !drawnFrom.contains(name) {
            let bytes = try [UInt8](Data(contentsOf: directory.appending(path: name)))
            // Fails here, not in the guest.
            _ = try PixelBuffer(png: bytes)
            try add(name, bytes)
        }
        let images = Set(loose.filter { !drawnFrom.contains($0) }.map { ($0 as NSString).deletingPathExtension })
        try bakeScenes(scenes, in: directory, images: images, atlases: atlasRegions, into: add)
        return output
    }

    /// What a scene file decodes to.
    private enum SceneFile {
        case scene(SpriteKitSceneArchive)
        case tileSets([SpriteKitTileSetArchive])
        case actions(SpriteKitActionArchive)
    }

    private static func bakeScenes(_ names: [String], in directory: URL, images: Set<String>,
                                   atlases: [String: Set<String>],
                                   into add: (String, [UInt8]) throws -> Void) throws {
        var files: [(name: String, file: SceneFile)] = []
        for name in names {
            let data = try Data(contentsOf: directory.appending(path: name))
            do {
                files.append((name, .scene(try SpriteKitSceneArchive.decode(data))))
            } catch let sceneError {
                if let sets = try? SpriteKitTileSetArchive.decode(data), !sets.isEmpty {
                    files.append((name, .tileSets(sets)))
                } else if let library = try? SpriteKitActionArchive.decode(data) {
                    files.append((name, .actions(library)))
                } else {
                    throw Failure("\(name) isn't a scene, tile set or action archive swift-sprite reads: \(sceneError)")
                }
            }
        }
        let sceneNames = Set(files.compactMap { file -> String? in
            guard case .scene = file.file else { return nil }
            return (file.name as NSString).deletingPathExtension
        })
        var tileSetNames: Set<String> = []
        for case let (_, .tileSets(sets)) in files {
            tileSetNames.formUnion(sets.compactMap(\.name))
        }

        for (name, file) in files {
            let stem = (name as NSString).deletingPathExtension
            var held: [(name: String, pixels: PixelBuffer)] = []
            // Images the archive holds become PNGs beside it; named ones are
            // checked against the folder and named as the app looks them up.
            let place = { (reference: SpriteKitSceneArchive.TextureReference) throws(Failure) -> SpriteKitSceneArchive.TextureReference in
                if let pixels = reference.image {
                    let image: String
                    if let index = held.firstIndex(where: { $0.pixels == pixels }) {
                        image = held[index].name
                    } else {
                        image = "\(stem).image\(held.count)"
                        held.append((image, pixels))
                    }
                    return SpriteKitSceneArchive.TextureReference(imageName: image, filtering: reference.filtering)
                }
                var (atlas, image) = BakedScene.imageName(reference.subtextureName ?? reference.imageName)
                if let named = reference.atlasName { atlas = BakedScene.imageName(named).image }
                if let atlas {
                    guard atlases[atlas]?.contains(image) == true else {
                        throw Failure("\(name) uses \(image) in the atlas \(atlas), which isn't in the folder")
                    }
                    return SpriteKitSceneArchive.TextureReference(imageName: image, atlasName: atlas,
                                                                  subtextureName: image, filtering: reference.filtering)
                }
                guard images.contains(image) || atlases.values.contains(where: { $0.contains(image) }) else {
                    throw Failure("\(name) uses the image \(image), which isn't in the folder")
                }
                return SpriteKitSceneArchive.TextureReference(imageName: image, filtering: reference.filtering)
            }
            let baked: [UInt8], fileExtension: String
            switch file {
            case let .scene(archive):
                var archive = try archive.mapTextureReferences(place)
                archive = archive.inliningShaderSources { file in
                    try? String(contentsOf: directory.appending(path: file), encoding: .utf8)
                }
                if let shader = archive.shaderFileNames.first {
                    throw Failure("\(name) uses the shader \(shader), which isn't in the folder")
                }
                for reference in archive.referenceNames {
                    let scene = BakedScene.sceneName(forReference: reference)
                    guard sceneNames.contains(scene) else {
                        throw Failure("\(name) refers to the scene \(scene), which isn't in the folder")
                    }
                }
                for set in archive.tileSetNames where !tileSetNames.contains(set) {
                    throw Failure("\(name) uses the tile set \(set), which isn't in the folder")
                }
                baked = archive.encoded()
                fileExtension = BakedScene.sceneExtension
            case let .tileSets(sets):
                var mapped: [SpriteKitTileSetArchive] = []
                for set in sets { mapped.append(try set.mapTextureReferences(place)) }
                baked = SpriteKitTileSetArchive.encoded(mapped)
                fileExtension = BakedScene.tileSetExtension
            case let .actions(library):
                baked = try library.mapTextureReferences(place).encoded()
                fileExtension = BakedScene.actionsExtension
            }
            for image in held {
                try add(image.name + ".png", CompressedPNG.encode(image.pixels))
            }
            try add("\(stem).\(fileExtension)", baked)
        }
    }

    /// Whether two URLs name the same folder, however they're spelled.
    private static func samePlace(_ a: URL, _ b: URL) -> Bool {
        func path(_ url: URL) -> String {
            var path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        return path(a) == path(b)
    }

    /// Bakes `source` into `destination`, making it.
    public static func bake(from source: URL, to destination: URL) async throws {
        let files = try await bake(directory: source)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for (name, bytes) in files {
            try Data(bytes).write(to: destination.appending(path: name))
        }
    }

    /// Returns the atlas's region names.
    @discardableResult
    private static func bakeAtlas(_ decoded: DecodedAtlas, named name: String,
                                  into add: (String, [UInt8]) throws -> Void) throws -> Set<String> {
        let backend = RecordingBackend()
        let atlases = try decoded.makeTextureAtlases(backend: backend)
        var pages: [BakedAtlas.Page] = []
        for (index, atlas) in atlases.enumerated() {
            let image = "\(name).page\(index).png"
            let (pixels, filtering) = try backend.texture(atlas.texture.id)
            try add(image, CompressedPNG.encode(pixels))
            let regions = atlas.regions.keys.sorted().map { BakedAtlas.Region(name: $0, rect: atlas.regions[$0]!) }
            pages.append(BakedAtlas.Page(image: image, filtering: filtering, regions: regions))
        }
        try add("\(name).\(BakedAtlas.fileExtension)", BakedAtlas(pages: pages).encoded())
        return Set(pages.flatMap { $0.regions.map(\.name) })
    }

    private static func bakeFont(_ font: DecodedBMFont, named name: String,
                                 into add: (String, [UInt8]) throws -> Void) throws {
        let image = "\(name).font.png"
        try add(image, CompressedPNG.encode(font.image))
        let document = font.document
        let glyphs = document.glyphs.compactMap { glyph -> BakedFont.Glyph? in
            guard let rect = font.regions[glyph.id] else { return nil }
            return BakedFont.Glyph(scalar: glyph.id, rect: rect,
                                   offset: Vector2(Float(glyph.xOffset), Float(glyph.yOffset)),
                                   advance: Float(glyph.xAdvance))
        }
        let kernings = document.kernings.map {
            BakedFont.Kerning(first: $0.first, second: $0.second, amount: Float($0.amount))
        }
        let size = abs(document.size)
        let baked = BakedFont(image: image, filtering: font.filtering, lineHeight: Float(document.lineHeight),
                              base: Float(document.base), size: Float(size > 0 ? size : document.lineHeight),
                              glyphs: glyphs, kernings: kernings)
        try add("\(name).\(BakedFont.fileExtension)", baked.encoded())
    }

    private static func bakeMap(_ map: TiledMap, named name: String,
                                into add: (String, [UInt8]) throws -> Void) throws {
        var sheets: [BakedTileMap.Sheet] = []
        for (index, sheet) in map.sheets.enumerated() {
            let image = "\(name).sheet\(index).png"
            try add(image, CompressedPNG.encode(sheet.image))
            sheets.append(BakedTileMap.Sheet(image: image, regions: sheet.regions))
        }
        let layers = map.layers.map {
            BakedTileMap.Layer(name: $0.name, tiles: $0.tiles, opacity: $0.opacity, isHidden: $0.isHidden, offset: $0.offset)
        }
        let baked = BakedTileMap(columns: map.columns, rows: map.rows, tileSize: map.tileSize, sheets: sheets, layers: layers)
        try add("\(name).\(BakedTileMap.fileExtension)", baked.encoded())
    }
}

/// Keeps what `DecodedAtlas` uploads, to write it out.
final class RecordingBackend: SpriteRenderBackend {

    var drawableSize: Vector2 { .zero }

    private var textures: [TextureID: (PixelBuffer, TextureFiltering)] = [:]

    private var nextID: UInt32 = 1

    func makeTexture(_ pixels: PixelBuffer, filtering: TextureFiltering) throws -> Texture {
        let id = TextureID(rawValue: nextID)
        nextID += 1
        textures[id] = (pixels, filtering)
        return Texture(id: id, textureSize: pixels.size)
    }

    func updateTexture(_ texture: Texture, with pixels: PixelBuffer) throws {
        guard let (_, filtering) = textures[texture.id] else { throw SpriteBaker.Failure("No texture to update") }
        textures[texture.id] = (pixels, filtering)
    }

    func destroyTexture(_ texture: Texture) {
        textures[texture.id] = nil
    }

    func render(_ frame: SpriteFrame, clearColor: Color) throws {
        throw SpriteBaker.Failure("Baking draws nothing")
    }

    func texture(_ id: TextureID) throws -> (PixelBuffer, TextureFiltering) {
        guard let texture = textures[id] else { throw SpriteBaker.Failure("An atlas page wasn't uploaded") }
        return texture
    }
}
