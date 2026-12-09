//
//  SceneSurfaceDriver.swift
//  DynamicScene
//

import DynamicGraphics
import SceneCore
import SceneGraph
import SwiftMath

/// Shows a scene on a surface: it gets the surface's frames and input, and
/// moves the scene on and draws it with a ``GLES2SceneBackend``.
///
/// - Each frame moves the scene on by the time since the last, at most
///   ``maximumStep``, so a frame after a stall doesn't jump: the first frame
///   moves it by nothing. A paused scene doesn't move; the view still draws
///   it, so the camera can move.
/// - With `.allowsCameraControl`, input moves the camera before the app
///   hears of it: one pointer orbits, two pinch, a scroll zooms.
final class SceneSurfaceDriver {

    /// The longest a frame moves the scene on.
    static let maximumStep: Int64 = 100_000_000

    /// Pixels of scroll for one step of zoom.
    static let scrollStep: Float = 40

    let events = SurfaceEvents()

    let backend: GLES2SceneBackend

    let renderer: SceneRenderer<GLES2SceneBackend>

    var scene: Scene {
        didSet {
            guard scene !== oldValue else { return }
            renderer.scene = scene
            lastTimestamp = nil
            orbit = nil
            ownCamera = nil
        }
    }

    /// The app's point of view: nil for the scene's first camera, or the
    /// view's own when the camera is controlled.
    var pointOfView: Node? {
        didSet {
            guard pointOfView !== oldValue else { return }
            orbit = nil
        }
    }

    var options: SceneViewOptions = []

    var input: SceneEvents?

    var onPointer: ((ScenePointer) -> Void)?

    var onKey: ((KeyEvent) -> Void)?

    /// The last frame's size in pixels, which pointers' rays are worked out
    /// in.
    private(set) var drawableSize: SIMD2<Float> = .zero

    private var lastTimestamp: Int64?

    /// The orbit the controlled camera is on, from its first frame or input.
    private(set) var orbit: OrbitCamera?

    /// The camera the view moves when the app gave none.
    private var ownCamera: Node?

    /// Pointers down, where they last were, for orbits and pinches.
    private var held: [Int32: SIMD2<Float>] = [:]

    /// A failure is printed once: a frame that fails will likely fail again.
    private var reportedFailure = false

    init(scene: Scene, backend: GLES2SceneBackend = GLES2SceneBackend()) {
        self.scene = scene
        self.backend = backend
        self.renderer = SceneRenderer(backend: backend, scene: scene)
        // The events hold the receiver, not the driver, so the driver goes
        // when its view does, while the host may still hold the events.
        let receiver = Receiver()
        self.receiver = receiver
        receiver.driver = Unmanaged.passUnretained(self)
        events.onFrame = { frame in receiver.driver?.takeUnretainedValue().draw(frame) }
        events.onContextLost = { receiver.driver?.takeUnretainedValue().backend.contextLost() }
        events.onPointer = { event in receiver.driver?.takeUnretainedValue().pointer(event) }
        events.onScroll = { _, y in receiver.driver?.takeUnretainedValue().scroll(y: y) }
        events.onKey = { key in receiver.driver?.takeUnretainedValue().key(key) }
        events.onFocus = { focused in
            if !focused { receiver.driver?.takeUnretainedValue().lostFocus() }
        }
    }

    private let receiver: Receiver

    deinit {
        receiver.driver = nil
    }

    /// The view left the screen: a frame after it shows again moves the
    /// scene by nothing.
    func stop() {
        lastTimestamp = nil
        held = [:]
    }

    /// The time to move the scene on by for a frame at `timestamp`.
    func step(to timestamp: Int64) -> Duration {
        defer { lastTimestamp = timestamp }
        guard let lastTimestamp else { return .zero }
        let elapsed = min(max(timestamp - lastTimestamp, 0), Self.maximumStep)
        return .nanoseconds(elapsed)
    }

    // MARK: Frames

    func draw(_ frame: SurfaceFrame) {
        backend.beginFrame(width: frame.width, height: frame.height)
        defer { backend.endFrame() }
        drawableSize = SIMD2(Float(frame.width), Float(frame.height))
        scene.update(by: step(to: frame.timestamp))
        renderer.autoenablesDefaultLighting = options.contains(.autoenablesDefaultLighting)
        renderer.pointOfView = cameraNode()
        var clear = SIMD4<Float>(0, 0, 0, 1)
        if case let .color(color) = scene.background.contents {
            clear = color
        }
        let target = RenderTargetDescriptor(width: Int(frame.width), height: Int(frame.height), clearColor: clear)
        do throws(RenderError) {
            try renderer.render(target: target)
        } catch {
            if !reportedFailure {
                reportedFailure = true
                if case let .backendFailure(reason) = error {
                    print("SceneView couldn't draw its scene: \(reason)")
                } else {
                    print("SceneView couldn't draw its scene.")
                }
            }
        }
    }

    // MARK: Camera

    /// The node the scene is seen from: the app's, else the view's own when
    /// it controls the camera, else nil for the scene's first camera.
    func cameraNode() -> Node? {
        guard options.contains(.allowsCameraControl) else {
            return pointOfView
        }
        let node = pointOfView ?? viewCamera()
        if orbit == nil {
            orbit = Self.orbit(around: scene, from: node)
            orbit?.apply(to: node)
        }
        return node
    }

    /// The view's own camera: where the scene's first camera is, with its
    /// lens, or a default one.
    private func viewCamera() -> Node {
        if let ownCamera {
            return ownCamera
        }
        let node = Node(name: "SceneView camera")
        let authored = scene.firstCameraNode
        node.camera = authored?.camera ?? Camera()
        if let authored {
            node.position = authored.worldTransform.translation
        }
        ownCamera = node
        return node
    }

    /// An orbit about the middle of the scene, from where `node` is: framing
    /// the scene when the node is at its middle.
    static func orbit(around scene: Scene, from node: Node) -> OrbitCamera {
        var orbit = OrbitCamera(framing: scene.rootNode)
        let offset = node.worldTransform.translation - orbit.target
        let distance = (offset * offset).sum().squareRoot()
        guard distance > 0.0001 else { return orbit }
        orbit.distance = distance
        orbit.pitch = Math.asin(min(max(offset.y / distance, -1), 1))
        orbit.yaw = Math.atan2(offset.x, offset.z)
        return orbit
    }

    /// Moves the controlled camera, if there is one.
    private func moveCamera(_ change: (inout OrbitCamera) -> Void) {
        guard options.contains(.allowsCameraControl) else { return }
        let node = cameraNode()!
        change(&orbit!)
        orbit!.apply(to: node)
    }

    // MARK: Input

    func pointer(_ event: PointerEvent) {
        let location = SIMD2(event.x, event.y)
        steer(event, at: location)
        let camera = renderer.cameraUniforms(for: scene, aspectRatio: drawableSize.y > 0 ? drawableSize.x / drawableSize.y : 1)
        let pointer = ScenePointer(
            id: event.id, kind: event.kind, phase: event.phase, buttons: event.buttons, location: location,
            ray: camera.ray(through: location, size: drawableSize), timestamp: event.timestamp, scene: scene)
        input?.receive(pointer)
        onPointer?(pointer)
    }

    /// Orbits with one pointer down and pinches with two, in points.
    private func steer(_ event: PointerEvent, at location: SIMD2<Float>) {
        switch event.phase {
        case .down:
            held[event.id] = location
        case .move:
            guard let last = held[event.id] else { return }
            let scale = max(events.scale, 1)
            if held.count == 1 {
                let delta = (location - last) / scale
                moveCamera { $0.drag(dx: delta.x, dy: delta.y) }
            } else if held.count == 2, let other = held.first(where: { $0.key != event.id })?.value {
                let before = Self.length(last - other), after = Self.length(location - other)
                if before > 0, after > 0 {
                    moveCamera { $0.distance = min(max($0.distance * before / after, 0.0001), 1e9) }
                }
            }
            held[event.id] = location
        case .up, .cancel:
            held[event.id] = nil
        }
    }

    func scroll(y: Float) {
        moveCamera { $0.zoom(y / Self.scrollStep) }
    }

    func key(_ key: KeyEvent) {
        input?.receive(key)
        onKey?(key)
    }

    func lostFocus() {
        input?.lostFocus()
    }

    private static func length(_ vector: SIMD2<Float>) -> Float {
        (vector * vector).sum().squareRoot()
    }

    /// What the surface's closures reach the driver through, cleared when the
    /// driver goes. Embedded Swift has no weak references.
    private final class Receiver {
        var driver: Unmanaged<SceneSurfaceDriver>?
    }
}
