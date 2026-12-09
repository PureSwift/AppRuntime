//
//  SceneView.swift
//  DynamicScene
//

import DynamicGraphics
import DynamicRuntime
import SceneGraph
// Guest builds call the frontend `SwiftUI`; host builds of this package
// can't, since Apple's SDK has one.
#if canImport(DynamicSwiftUI)
import DynamicSwiftUI
#else
import SwiftUI
#endif

/// What a `SceneView` does besides drawing.
public struct SceneViewOptions: OptionSet, Sendable {

    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The view moves the camera: one pointer or the mouse orbits about the
    /// middle of the scene, two pinch, a scroll zooms. It moves a camera of
    /// its own, starting where the scene's first camera is, unless the app
    /// gives a `pointOfView`, which it moves instead.
    public static var allowsCameraControl: Self { Self(rawValue: 1) }

    /// A scene without lights is lit from the camera, as SceneKit's views
    /// light it.
    public static var autoenablesDefaultLighting: Self { Self(rawValue: 2) }
}

/// A view that shows a 3D scene, swift-scene's `Scene`: each frame the
/// host gives its surface, the scene moves on (actions, constraints, its
/// systems) and is drawn with OpenGL ES 2.0.
///
/// ```swift
/// struct ContentView: View {
///     let scene: SceneGraph.Scene
///
///     var body: some View {
///         SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
///             .onScenePointer { pointer in
///                 guard pointer.phase == .up, let hit = pointer.hits.first else { return }
///                 hit.node.runAction(.scale(by: 1.2, duration: .milliseconds(200)))
///             }
///     }
/// }
/// ```
///
/// - The surface sets the pace: there's no frame rate to choose.
/// - A paused scene (`isPaused`) is still drawn, so the camera can move.
/// - It needs the `graphics` capability, as any `Surface` does.
public struct SceneView: View {

    let scene: SceneGraph.Scene

    let pointOfView: Node?

    let options: SceneViewOptions

    let events: SceneEvents?

    var onPointer: ((ScenePointer) -> Void)?

    var onKey: ((KeyEvent) -> Void)?

    @State private var owner = SceneViewOwner()

    /// - Parameters:
    ///   - scene: The scene to show. Another scene in a later update
    ///     replaces it.
    ///   - pointOfView: The node to see the scene from; the scene's first
    ///     camera when nil, or a camera framing the whole scene.
    ///   - options: Camera control and default lighting.
    ///   - events: Where the surface's pointers and keys go, for the game to
    ///     read.
    public init(scene: SceneGraph.Scene, pointOfView: Node? = nil, options: SceneViewOptions = [], events: SceneEvents? = nil) {
        self.scene = scene
        self.pointOfView = pointOfView
        self.options = options
        self.events = events
    }

    public var body: some View {
        GLSurface(owner.show(self))
            .onDisappear {
                owner.driver?.stop()
            }
    }

    /// Calls `action` with each pointer event, with its ray into the scene.
    public func onScenePointer(_ action: @escaping (ScenePointer) -> Void) -> SceneView {
        var view = self
        view.onPointer = action
        return view
    }

    /// Calls `action` with each key event.
    public func onSceneKey(_ action: @escaping (KeyEvent) -> Void) -> SceneView {
        var view = self
        view.onKey = action
        return view
    }
}

/// A `SceneView`'s surface and what draws on it, kept across updates.
final class SceneViewOwner {

    private(set) var driver: SceneSurfaceDriver?

    private var surface: (any Surface)?

    /// Takes the view's scene and settings, making the surface the first
    /// time. Returns the identifier the `GLSurface` carries.
    func show(_ view: SceneView) -> Int32 {
        let driver: SceneSurfaceDriver
        if let made = self.driver {
            driver = made
            driver.scene = view.scene
        } else {
            driver = SceneSurfaceDriver(scene: view.scene)
            self.driver = driver
        }
        driver.pointOfView = view.pointOfView
        driver.options = view.options
        driver.input = view.events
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
