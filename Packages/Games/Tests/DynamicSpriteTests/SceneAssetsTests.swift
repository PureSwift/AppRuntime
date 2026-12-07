import Foundation
import Testing
import BakedSprites
import DynamicFonts
import RuntimeNative
import SpriteBaking
import SpriteCore
import SpriteFormats
import SpriteGraph
@testable import DynamicSprite

/// SpriteKit `.sks` files from swift-sprite's tests, baked with
/// `SpriteBaker` and built as a guest builds them: the same nodes as
/// building the source archive directly.
@MainActor @Suite(.serialized) struct SceneAssetsTests {

    static func scenes() throws -> URL {
        try #require(Bundle.module.url(forResource: "Fixtures/Scenes", withExtension: nil))
    }

    static func baked() async throws -> [String: [UInt8]] {
        try await SpriteBaker.bake(directory: scenes())
    }

    static func loaded() async throws -> SpriteAssets {
        FontFaceProxy.register(StandInFontFace.self, in: NativeRuntime.shared)
        let assets = SpriteAssets(store: TextureStore())
        try assets.add(try await baked())
        return assets
    }

    @Test func bakesEachKindOfSceneFile() async throws {
        let files = try await Self.baked()
        #expect(files.keys.sorted() == [
            "ReferenceTarget.spritescene",
            "action-library.spriteactions",
            "attributed.spritescene",
            "references.spritescene",
            "sample.page0.png", "sample.spriteatlas",
            "sound-actions.spritescene",
            // The images textures.sks holds.
            "textures.image0.png", "textures.image1.png",
            "textures.spritescene",
            "tiles-external.spritescene",
            "tilesets.spritetileset",
        ])
        let assets = try await Self.loaded()
        #expect(assets.sceneNames == ["ReferenceTarget", "attributed", "references", "sound-actions", "textures",
                                      "tiles-external"])
        #expect(assets.tileSetNames.contains("Terrain"))
        #expect(assets.actionLibraryNames == ["action-library"])
        #expect(assets.imageNames == ["textures.image0", "textures.image1"])
    }

    /// The source archive's nodes, with each texture found as the baker
    /// names it, and images it holds made into textures of their size.
    func direct(_ name: String, assets: SpriteAssets) throws -> Node {
        let directory = try Self.scenes()
        let archive = try SpriteKitSceneArchive.decode(Data(contentsOf: directory.appending(path: name + ".sks")))
        func texture(_ reference: SpriteKitSceneArchive.TextureReference) -> Texture? {
            if let image = reference.image { return Texture(id: TextureID(rawValue: 999), textureSize: image.size) }
            var (atlas, image) = BakedScene.imageName(reference.subtextureName ?? reference.imageName)
            if let named = reference.atlasName { atlas = BakedScene.imageName(named).image }
            return assets.sceneTexture(SpriteKitSceneArchive.TextureReference(
                imageName: image, atlasName: atlas, filtering: reference.filtering))
        }
        let sizes = archive.labelFonts
        return try archive.makeNode(
            textureResolver: texture,
            fontResolver: { font in assets.labelFont(named: font, size: sizes[font] ?? 32) },
            tileSetResolver: { set in
                try SpriteKitTileSetArchive.decode(Data(contentsOf: directory.appending(path: "tilesets.sks")))
                    .first { $0.name == set }?.mapTextureReferences { reference in reference }
            },
            referenceResolver: { reference in
                try SpriteKitSceneArchive.decode(Data(contentsOf: directory.appending(path: reference + ".sks")))
            },
            soundResolver: { _ in { _ in } })
    }

    @Test(arguments: ["textures", "references", "tiles-external", "attributed", "sound-actions"])
    func buildsWhatTheSourceBuilds(_ name: String) async throws {
        let assets = try await Self.loaded()
        let baked = try #require(try assets.scene(named: name))
        #expect(Self.describe(baked) == Self.describe(try direct(name, assets: assets)))
    }

    @Test func texturesComeFromTheAtlas() async throws {
        let assets = try await Self.loaded()
        let scene = try #require(try assets.scene(named: "tiles-external"))
        var maps: [TileMap] = []
        func collect(_ node: Node) {
            if let map = node as? TileMap { maps.append(map) }
            node.children.forEach(collect)
        }
        collect(scene)
        #expect(!maps.isEmpty)
        let page = try #require(assets.atlas(named: "sample")?.first)
        #expect(maps.allSatisfy { map in map.tileSet.textures.values.allSatisfy { $0.id == page.texture.id } })
    }

    @Test func librariesGiveTheirActions() async throws {
        let assets = try await Self.loaded()
        let actions = try #require(try assets.actions(named: "action-library"))
        let direct = try SpriteKitActionArchive.decode(
            Data(contentsOf: try Self.scenes().appending(path: "action-library.sks")))
        #expect(actions.keys.sorted() == direct.actionNames)
        #expect(try assets.actions(named: "missing") == nil)
        #expect(try assets.scene(named: "missing") == nil)
    }

    @Test func soundActionsPlayFromTheBundle() async throws {
        let assets = try await Self.loaded()
        let node = Node()
        SpriteAssets.playSound("hit.wav")(node)
        let sound = try #require(node.children.first as? AudioNode)
        #expect(sound.fileName == "Sounds/hit.wav" && sound.state == .playing && !sound.autoplayLooped)
        _ = assets
    }

    @Test func checksWhatScenesUse() async throws {
        let files = try await Self.baked()
        let assets = SpriteAssets(store: TextureStore())

        var lost = files
        lost["ReferenceTarget.spritescene"] = nil
        #expect(throws: SpriteAssets.Error.scene("references.spritescene", .missingReference("ReferenceTarget"))) {
            try assets.add(lost)
        }

        var noAtlas = files
        noAtlas["sample.spriteatlas"] = nil
        noAtlas["sample.page0.png"] = nil
        #expect(throws: SpriteAssets.Error.self) { try assets.add(noAtlas) }

        var noSets = files
        noSets["tilesets.spritetileset"] = nil
        #expect(throws: SpriteAssets.Error.scene("tiles-external.spritescene", .missingTileSet("Terrain"))) {
            try assets.add(noSets)
        }

        var damaged = files
        damaged["textures.spritescene"]!.removeLast()
        #expect(throws: SpriteAssets.Error.scene("textures.spritescene", .invalid("Truncated baked scene archive"))) {
            try assets.add(damaged)
        }
        #expect(assets.sceneNames.isEmpty && assets.imageNames.isEmpty)
    }

    @Test func bakingNamesWhatIsMissing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SceneAssetsTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.copyItem(at: Self.scenes().appending(path: "action-library.sks"),
                                         to: folder.appending(path: "action-library.sks"))
        await #expect {
            try await SpriteBaker.bake(directory: folder)
        } throws: { error in
            "\(error)" == "action-library.sks uses wide in the atlas sample, which isn't in the folder"
        }
    }

    /// A node tree as text: each node's kind, name, transform, look and
    /// children.
    static func describe(_ node: Node, depth: Int = 0) -> String {
        var line = String(repeating: "  ", count: depth) + String(describing: type(of: node))
        line += " \(node.name ?? "-") \(node.position) \(node.zRotation) \(node.xScale),\(node.yScale)"
        line += " \(node.alpha) \(node.isHidden) \(node.zPosition) actions:\(node.hasActions)"
        if let sprite = node as? Sprite {
            line += " \(sprite.size) \(sprite.color) \(sprite.anchorPoint) \(sprite.texture?.textureSize ?? .zero)"
        }
        if let label = node as? Label { line += " \(label.text ?? "") \(label.fontSize)" }
        if let map = node as? TileMap { line += " \(map.columns)x\(map.rows)" }
        return ([line] + node.children.map { describe($0, depth: depth + 1) }).joined(separator: "\n")
    }
}
