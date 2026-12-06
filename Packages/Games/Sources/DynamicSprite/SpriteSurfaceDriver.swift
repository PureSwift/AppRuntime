//
//  SpriteSurfaceDriver.swift
//  DynamicSprite
//

import DynamicGraphics
import SpriteCore
import SpriteGraph

/// Shows a scene on a surface: it gets the surface's frames and input, and
/// advances and draws the scene with a ``GLES2SpriteBackend``.
///
/// - The first frame tells the scene it's shown (`moveToView(ofSize:)`),
///   with the drawable's size in pixels; ``stop()`` tells it it isn't. A
///   `resizeFill` scene follows the drawable's size each frame.
/// - Each frame advances the scene by the time since the last, at most
///   ``maximumStep``, so a frame after a stall doesn't jump: the first frame
///   advances it by nothing.
/// - A paused view draws the scene without advancing it.
/// - Pointers are converted to the scene's coordinates and keys passed on,
///   through ``SpriteInput``.
final class SpriteSurfaceDriver {

    /// The longest a frame advances the scene.
    static let maximumStep: Int64 = 100_000_000

    let events = SurfaceEvents()

    let backend: GLES2SpriteBackend

    var scene: SpriteGraph.Scene {
        didSet {
            guard scene !== oldValue else { return }
            onSceneActor { oldValue.moveFromView() }
            isShowing = false
            lastTimestamp = nil
        }
    }

    var isPaused = false

    var input: SpriteInput?

    var onPointer: SceneAction<ScenePointer>?

    var onKey: SceneAction<KeyEvent>?

    /// Whether the scene was told it's shown, and not yet that it stopped.
    private(set) var isShowing = false

    private var lastTimestamp: Int64?

    /// A failure is printed once: a frame that fails will likely fail again.
    private var reportedFailure = false

    init(scene: SpriteGraph.Scene, backend: GLES2SpriteBackend = GLES2SpriteBackend()) {
        self.scene = scene
        self.backend = backend
        // The events hold the receiver, not the driver, so the driver goes
        // when its view does, while the host may still hold the events.
        let receiver = Receiver()
        self.receiver = receiver
        receiver.driver = Unmanaged.passUnretained(self)
        events.onFrame = { frame in receiver.driver?.takeUnretainedValue().draw(frame) }
        events.onContextLost = { receiver.driver?.takeUnretainedValue().backend.contextLost() }
        events.onPointer = { event in receiver.driver?.takeUnretainedValue().pointer(event) }
        events.onKey = { key in receiver.driver?.takeUnretainedValue().key(key) }
        events.onFocus = { focused in
            if !focused { receiver.driver?.takeUnretainedValue().input?.lostFocus() }
        }
    }

    private let receiver: Receiver

    deinit {
        receiver.driver = nil
        stop()
    }

    /// The scene isn't shown any more. The next frame shows it again.
    func stop() {
        guard isShowing else { return }
        isShowing = false
        lastTimestamp = nil
        let scene = self.scene
        onSceneActor { scene.moveFromView() }
    }

    /// The time to advance the scene by for a frame at `timestamp`.
    func step(to timestamp: Int64) -> Duration {
        defer { lastTimestamp = timestamp }
        guard let lastTimestamp else { return .zero }
        let elapsed = min(max(timestamp - lastTimestamp, 0), Self.maximumStep)
        return .nanoseconds(elapsed)
    }

    func draw(_ frame: SurfaceFrame) {
        backend.beginFrame(width: frame.width, height: frame.height)
        defer { backend.endFrame() }
        let size = backend.drawableSize
        let showing = isShowing
        isShowing = true
        let deltaTime = step(to: frame.timestamp)
        let scene = self.scene, paused = isPaused
        // The host calls on the main thread, where the scene draws.
        nonisolated(unsafe) let backend = self.backend
        let drew: Bool = onSceneActor {
            if !showing {
                scene.moveToView(ofSize: size)
            }
            do {
                if paused {
                    try backend.render(scene.makeFrame(viewportSize: size), clearColor: scene.backgroundColor)
                } else {
                    try scene.present(on: backend, deltaTime: deltaTime)
                }
                return true
            } catch {
                return false
            }
        }
        if !drew, !reportedFailure {
            reportedFailure = true
            print("SpriteView couldn't draw its scene.")
        }
    }

    func pointer(_ event: PointerEvent) {
        let pointer = ScenePointer(event, in: scene)
        input?.receive(pointer)
        if let onPointer {
            onSceneActor { onPointer(pointer) }
        }
    }

    func key(_ key: KeyEvent) {
        input?.receive(key)
        if let onKey {
            onSceneActor { onKey(key) }
        }
    }

    /// What the surface's closures reach the driver through, cleared when the
    /// driver goes. Embedded Swift has no weak references.
    private final class Receiver {
        var driver: Unmanaged<SpriteSurfaceDriver>?
    }
}
