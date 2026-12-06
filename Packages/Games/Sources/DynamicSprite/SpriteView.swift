//
//  SpriteView.swift
//  DynamicSprite
//

import DynamicGraphics
import DynamicRuntime
import SpriteGraph
// Guest builds call the frontend `SwiftUI`; host builds of this package
// can't, since Apple's SDK has one.
#if canImport(DynamicSwiftUI)
import DynamicSwiftUI
#else
import SwiftUI
#endif

/// A view that shows a sprite scene, SpriteKit's `SpriteView`: the scene
/// advances and draws each frame the host gives its surface, with OpenGL ES
/// 2.0.
///
/// ```swift
/// struct ContentView: View {
///     let game: Game
///     let input: SpriteInput
///
///     var body: some View {
///         SpriteView(scene: game, input: input)
///             .onScenePointer { pointer in
///                 if pointer.phase == .down { game.fire(at: pointer.location) }
///             }
///     }
/// }
/// ```
///
/// The closures may touch nodes: in host builds, whose nodes are on the
/// main actor, they run there (``SceneAction``).
///
/// - The surface sets the pace: there's no frame rate to choose.
/// - The scene is told it's shown on its first frame, and that it isn't
///   when the view leaves the screen.
/// - It needs the `graphics` capability, as any `Surface` does.
public struct SpriteView: View {

    let scene: SpriteGraph.Scene

    let isPaused: Bool

    let input: SpriteInput?

    var onPointer: SceneAction<ScenePointer>?

    var onKey: SceneAction<KeyEvent>?

    @State private var owner = SpriteViewOwner()

    /// - Parameters:
    ///   - scene: The scene to show. Another scene in a later update
    ///     replaces it, as SpriteKit's view presents a new scene.
    ///   - isPaused: Draws the scene without advancing it.
    ///   - input: Where the surface's pointers and keys go, for the game to read.
    public init(scene: SpriteGraph.Scene, isPaused: Bool = false, input: SpriteInput? = nil) {
        self.scene = scene
        self.isPaused = isPaused
        self.input = input
    }

    public var body: some View {
        GLSurface(owner.show(self))
            .onDisappear {
                owner.driver?.stop()
            }
    }

    /// Calls `action` with each pointer event, at its place in the scene.
    public func onScenePointer(_ action: @escaping SceneAction<ScenePointer>) -> SpriteView {
        var view = self
        view.onPointer = action
        return view
    }

    /// Calls `action` with each key event.
    public func onSceneKey(_ action: @escaping SceneAction<KeyEvent>) -> SpriteView {
        var view = self
        view.onKey = action
        return view
    }
}

/// A `SpriteView`'s surface and what draws on it, kept across updates.
final class SpriteViewOwner {

    private(set) var driver: SpriteSurfaceDriver?

    private var surface: (any Surface)?

    /// Takes the view's scene and settings, making the surface the first
    /// time. Returns the identifier the `GLSurface` carries.
    func show(_ view: SpriteView) -> Int32 {
        let driver: SpriteSurfaceDriver
        if let made = self.driver {
            driver = made
            driver.scene = view.scene
        } else {
            driver = SpriteSurfaceDriver(scene: view.scene)
            self.driver = driver
        }
        driver.isPaused = view.isPaused
        driver.input = view.input
        driver.onPointer = view.onPointer
        driver.onKey = view.onKey
        if let surface {
            return surface.identifier()
        }
        let surface = SurfaceProxy.make(driver.events)
        self.surface = surface
        return surface.identifier()
    }
}
