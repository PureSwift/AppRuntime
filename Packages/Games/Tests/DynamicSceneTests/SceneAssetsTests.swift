import Testing
import SceneFormats
@testable import DynamicScene

/// A 2 by 1 PNG: red, then half-transparent blue.
func texturePNG() throws -> [UInt8] {
    try PNGEncoder.encode(ImageBuffer(width: 2, height: 1, format: .rgba8, pixels: [255, 0, 0, 255, 0, 0, 255, 128]))
}

/// A box with the texture, which `scene-convert --baked` would have put
/// beside `ship.scene`.
func shipScene() -> Scene {
    let material = Material()
    material.diffuse = .texture(.path("ship_textures/image0.png"))
    let box = Geometry.box()
    box.materials = [material]
    return Scene {
        Node(name: "box", geometry: box)
        Node(name: "camera").camera(Camera()).positioned(at: [0, 0, 5]).looking(at: .zero)
    }
}

/// The files a baked ship leaves in the bundle's Scenes folder.
func shipFiles() throws -> [String: [UInt8]] {
    ["ship.scene": try shipScene().archive(), "ship_textures/image0.png": try texturePNG(), "notes.txt": Array("hi".utf8)]
}

@Suite struct SceneAssetsTests {

    @Test func aBakedSceneReadsBack() throws {
        let assets = SceneAssets()
        assets.add(try shipFiles())
        #expect(assets.sceneNames == ["ship"])
        let scene = try assets.scene(named: "ship")
        let box = try #require(scene.rootNode.childNode(named: "box"))
        #expect(box.geometry?.firstMaterial?.diffuse == .texture(.path("ship_textures/image0.png")))
        #expect(scene.rootNode.childNode(named: "camera")?.camera != nil)
    }

    @Test func eachSceneOfANameIsNew() throws {
        let assets = SceneAssets()
        assets.add(try shipFiles())
        let first = try assets.scene(named: "ship"), second = try assets.scene(named: "ship")
        #expect(first.rootNode.childNode(named: "box") !== second.rootNode.childNode(named: "box"))
    }

    @Test func aMissingSceneIsNotFound() {
        #expect(throws: SceneLoadError.notFound("ship")) { try SceneAssets().scene(named: "ship") }
    }

    @Test func aSceneOfAnotherVersionIsRefused() throws {
        var bytes = try shipScene().archive()
        // The version follows the four-byte magic, little-endian.
        bytes[4] = 9
        let assets = SceneAssets()
        assets.add(["ship.scene": bytes])
        #expect(throws: SceneLoadError.version("ship", 9)) { try assets.scene(named: "ship") }
    }

    @Test func aDamagedSceneIsAnError() throws {
        let bytes = try shipScene().archive()
        let assets = SceneAssets()
        assets.add(["ship.scene": Array(bytes.dropLast(7))])
        #expect {
            try assets.scene(named: "ship")
        } throws: { error in
            guard case let .damaged(name, _) = error as? SceneLoadError else { return false }
            return name == "ship"
        }
    }

    @Test func scenesInFoldersAreNotScenes() throws {
        let assets = SceneAssets()
        assets.add(["more/ship.scene": try shipScene().archive()])
        #expect(assets.sceneNames.isEmpty)
    }

    @Test func pngTexturesDecodeOnce() throws {
        let assets = SceneAssets()
        assets.add(try shipFiles())
        let image = try #require(assets.image(atPath: "ship_textures/image0.png"))
        #expect(image.width == 2 && image.height == 1 && image.format == .rgba8)
        #expect(image.pixels == [255, 0, 0, 255, 0, 0, 255, 128])
        #expect(assets.image(atPath: "ship_textures/image0.png") == image)
        #expect(assets.image(atPath: "notes.txt") == nil)
        #expect(assets.image(atPath: "elsewhere.png") == nil)
    }

    @Test func theLoaderReadsPathsAndNames() throws {
        let assets = SceneAssets()
        assets.add(try shipFiles())
        let load = assets.textureLoader
        #expect(load(.path("ship_textures/image0.png"))?.width == 2)
        #expect(load(.named("ship_textures/image0"))?.width == 2)
        #expect(load(.named("missing")) == nil)
    }

    @Test func sceneNamedLooksInTheSharedAssets() throws {
        SceneAssets.shared.add(["scene-named-test.scene": try shipScene().archive()])
        #expect(try Scene.named("scene-named-test").rootNode.childNode(named: "box") != nil)
    }
}
