import DynamicRuntime
import DynamicGraphics
import DynamicScene
import SceneGraph
// Guest builds call the frontend `SwiftUI`; host builds of this package
// can't, since Apple's SDK has one. A guest package just says `import SwiftUI`.
#if canImport(DynamicSwiftUI)
import DynamicSwiftUI
#else
import SwiftUI
#endif

/// The example 3D scene (Contracts/Scenes.md): a ship baked from
/// `resources/Scenes/ship.obj` turns over a floor in a ring of crates.
/// swift-scene's engine runs in the guest and draws with OpenGL ES 2.0 on
/// a surface.
///
/// - `guest.py bundle` bakes the ship with `scene-convert --baked`: the
///   guest reads `ship.scene` and its texture, not the OBJ.
/// - Dragging turns the camera about the scene; a tap on a crate makes it
///   hop, and a tap on the ship makes it pulse, found by the ray through the
///   pointer.
/// - A `SceneSystem` turns the ship, and the scene's physics world, with
///   ScenePhysics over Physics3D (Box3D in Swift), moves the crates.

// MARK: - Model

/// What the SwiftUI around the scene shows. The scene and the views both
/// use it on the main thread.
@Observable
final class ShowcaseModel: @unchecked Sendable {

    enum Assets: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    var assets: Assets = .loading

    var taps = 0

    var showcase: Showcase?

    var score: String { "Taps \(taps)" }

    /// Makes the showcase from the loaded `ship.scene`.
    func loaded() {
        do throws(SceneLoadError) {
            showcase = Showcase(ship: try SceneGraph.Scene.named("ship"))
            assets = .loaded
        } catch {
            assets = .failed(Self.describe(error))
        }
    }

    /// Which scene it was: Embedded Swift can't print an error.
    static func describe(_ error: SceneLoadError) -> String {
        switch error {
        case let .notFound(name): "there's no \(name).scene"
        case let .version(name, _): "\(name).scene was baked by another swift-scene"
        case let .damaged(name, _): "\(name).scene is damaged"
        }
    }

    static func describe(_ error: SceneAssets.Error) -> String {
        switch error {
        case let .file(path, _): "couldn't read \(path)"
        }
    }
}

// MARK: - Views

struct ContentView: View {

    let model: ShowcaseModel

    var body: some View {
        VStack(spacing: 12) {
            switch model.assets {
            case .loading:
                Text("Loading the scene…")
            case let .failed(message):
                Text("The scene didn't load: \(message)")
            case .loaded:
                if let showcase = model.showcase {
                    SceneView(scene: showcase.scene, options: [.allowsCameraControl])
                        .onScenePointer { pointer in
                            if showcase.pointer(pointer) {
                                model.taps = showcase.taps
                            }
                        }
                        .frame(height: 480)
                }
                Text(model.score)
                    .accessibilityIdentifier("taps")
                Text("Drag to turn the camera; tap the ship or a crate.")
            }
        }
        .padding()
    }
}

#if canImport(DynamicSwiftUI)
typealias AppScene = DynamicSwiftUI.Scene
#else
typealias AppScene = SwiftUI.Scene
#endif

struct ExampleSceneApp: App {

    let model = ShowcaseModel()

    init() {
        let model = self.model
        SceneAssets.shared.load { result in
            switch result {
            case .success:
                model.loaded()
            case let .failure(error):
                model.assets = .failed(ShowcaseModel.describe(error))
            }
        }
    }

    var body: some AppScene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}

/// The app's entry point. The host calls it once after loading the slice.
@_expose(wasm, "rt_main")
@c(rt_main)
public func exampleSceneMain() -> rt_status {
    Runtime.main { ExampleSceneApp.run() }
}
