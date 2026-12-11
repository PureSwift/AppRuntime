import Foundation
import Testing
import DynamicGraphics
import SceneFormats
@testable import DynamicScene
@testable import ExampleScene

/// The example's ship, read from its OBJ as `scene-convert --baked` reads
/// it, then through the baked form.
func bakedShip() throws -> Scene {
    let obj = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Examples/ExampleScene/resources/Scenes/ship.obj")
    return try Scene(archive: try SceneAssetFile(url: obj).load().archive())
}

/// A pointer from the showcase's camera toward a point in the scene.
func pointer(_ phase: PointerPhase, toward point: SIMD3<Float>, in showcase: Showcase,
             at location: SIMD2<Float> = [100, 100]) -> ScenePointer {
    let eye = showcase.scene.rootNode.childNode(named: "camera")!.worldTransform.translation
    let direction = point - eye
    let ray = Ray(origin: eye, direction: direction / (direction * direction).sum().squareRoot())
    return ScenePointer(id: 0, kind: .touch, phase: phase, buttons: [], location: location, ray: ray, timestamp: 0,
                        scene: showcase.scene)
}

@Suite struct ShowcaseTests {

    @Test func theBakedShipHasItsTexture() throws {
        let ship = try bakedShip()
        var textures: [TextureSource] = []
        ship.rootNode.enumerateHierarchy { node, _ in
            for material in node.geometry?.materials ?? [] {
                if case let .texture(source) = material.diffuse.contents { textures.append(source) }
            }
        }
        #expect(textures.count == 1)
        guard case let .path(path)? = textures.first else { return }
        #expect(path.hasSuffix("ship.png"))
    }

    @Test func theShipMovesIntoTheShowcase() throws {
        let model = try bakedShip()
        let showcase = Showcase(ship: model)
        #expect(model.rootNode.children.isEmpty)
        var geometries = 0
        showcase.ship.enumerateHierarchy { node, _ in geometries += node.geometry == nil ? 0 : 1 }
        #expect(geometries == 1)
        #expect(showcase.crates.count == Showcase.crateCount)
        #expect(showcase.scene.firstCameraNode?.name == "camera")
    }

    @Test func theShipTurns() throws {
        let showcase = Showcase(ship: try bakedShip())
        showcase.scene.update(by: .seconds(1))
        #expect(abs(showcase.ship.eulerAngles.y - 0.8) < 0.001)
    }

    @Test func theCratesRestOnTheFloor() throws {
        let showcase = Showcase(ship: try bakedShip())
        let start = showcase.crates.map(\.position)
        for _ in 0 ..< 120 {
            showcase.scene.update(by: .milliseconds(16))
        }
        for (crate, position) in zip(showcase.crates, start) {
            let moved = crate.position - position
            #expect((moved * moved).sum().squareRoot() < 0.01)
        }
    }

    @Test func aTapOnACrateMakesItHop() throws {
        let showcase = Showcase(ship: try bakedShip())
        let crate = showcase.crates[0]
        let start = crate.position
        #expect(!showcase.pointer(pointer(.down, toward: crate.position, in: showcase)))
        #expect(showcase.pointer(pointer(.up, toward: crate.position, in: showcase)))
        #expect(showcase.taps == 1)
        // Up, turning, then down again where it was.
        var highest = start.y
        for _ in 0 ..< 30 {
            showcase.scene.update(by: .milliseconds(16))
            highest = max(highest, crate.position.y)
        }
        #expect(highest > start.y + 0.5)
        #expect(abs(crate.eulerAngles.y) > 0.5)
        for _ in 0 ..< 180 {
            showcase.scene.update(by: .milliseconds(16))
        }
        #expect(abs(crate.position.y - start.y) < 0.01)
        #expect(abs(crate.position.x - start.x) < 0.05)
        #expect(abs(crate.position.z - start.z) < 0.05)
        // The other crates stayed put.
        #expect(abs(showcase.crates[1].position.y - start.y) < 0.01)
    }

    @Test func aTapOnTheShipPulsesTheWholeShip() throws {
        let showcase = Showcase(ship: try bakedShip())
        showcase.pointer(pointer(.down, toward: [0, 0.7, 0], in: showcase))
        #expect(showcase.pointer(pointer(.up, toward: [0, 0.7, 0], in: showcase)))
        #expect(showcase.ship.hasActions)
    }

    @Test func aDragOrAMissIsNoTap() throws {
        let showcase = Showcase(ship: try bakedShip())
        let crate = showcase.crates[0].position
        showcase.pointer(pointer(.down, toward: crate, in: showcase, at: [100, 100]))
        #expect(!showcase.pointer(pointer(.up, toward: crate, in: showcase, at: [160, 100])))
        // The floor, between crates.
        showcase.pointer(pointer(.down, toward: [-1, 0, 3.5], in: showcase))
        #expect(!showcase.pointer(pointer(.up, toward: [-1, 0, 3.5], in: showcase)))
        // An up with no down.
        #expect(!showcase.pointer(pointer(.up, toward: crate, in: showcase)))
        #expect(showcase.taps == 0)
    }

    @Test func theModelMakesTheShowcaseOnceLoaded() throws {
        let missing = ShowcaseModel()
        let assets = SceneAssets.shared
        if assets.sceneNames.contains("ship") == false {
            missing.loaded()
            #expect(missing.assets == .failed("there's no ship.scene"))
        }
        assets.add(["ship.scene": try bakedShip().archive()])
        let model = ShowcaseModel()
        model.loaded()
        #expect(model.assets == .loaded)
        #expect(model.showcase != nil)
    }
}
