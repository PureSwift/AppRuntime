//
//  SceneEvents.swift
//  DynamicScene
//

import DynamicGraphics
import SceneCore
import SceneGraph

/// A pointer over a scene: a `PointerEvent`, with the ray from the point of
/// view through it.
///
/// ```swift
/// SceneView(scene: scene)
///     .onScenePointer { pointer in
///         guard pointer.phase == .up, let hit = pointer.hits.first else { return }
///         hit.node.runAction(.scale(by: 1.2, duration: .milliseconds(200)))
///     }
/// ```
public struct ScenePointer {

    /// Names one pointer from `down` to `up` or `cancel`; the mouse is 0.
    public var id: Int32

    public var kind: PointerKind

    public var phase: PointerPhase

    public var buttons: PointerButtons

    /// Where it is in the view, in pixels from the top left.
    public var location: SIMD2<Float>

    /// From the point of view through the pointer, into the scene, in world
    /// space; the direction is a unit vector, so hits' distances are world
    /// lengths.
    public var ray: Ray

    /// Nanoseconds on the `Clock.now()` timeline.
    public var timestamp: Int64

    /// The scene the ray goes into.
    public let scene: Scene

    public init(id: Int32, kind: PointerKind, phase: PointerPhase, buttons: PointerButtons,
                location: SIMD2<Float>, ray: Ray, timestamp: Int64, scene: Scene) {
        self.id = id
        self.kind = kind
        self.phase = phase
        self.buttons = buttons
        self.location = location
        self.ray = ray
        self.timestamp = timestamp
        self.scene = scene
    }

    /// The visible geometry under the pointer, nearest first:
    /// `scene.hitTest(ray)`, worked out each time it's read.
    public var hits: [HitTestResult] {
        scene.hitTest(ray)
    }
}

/// The input of a `SceneView`'s surface, for a game to read each frame, in
/// a `SceneSystem`, or to be told of as it comes.
///
/// ```swift
/// final class Steering: SceneSystem {
///     let events: SceneEvents
///     let ship: Node
///
///     func update(_ scene: Scene, by delta: Duration) {
///         if events.isPressed(.left) { ship.eulerAngles.y += 0.05 }
///     }
/// }
///
/// SceneView(scene: scene, events: events)
/// ```
///
/// Keys go to the surface with focus: a click or tap on it gives it focus.
/// Losing focus lets go of every key.
public final class SceneEvents {

    /// A pointer went down, moved, went up, or was cancelled.
    public var onPointer: ((ScenePointer) -> Void)?

    /// A key went down or up.
    public var onKey: ((KeyEvent) -> Void)?

    /// The pointers in contact, and the mouse wherever it last was, by ID.
    public private(set) var pointers: [Int32: ScenePointer] = [:]

    /// The keys held.
    private var pressed: Set<KeyCode> = []

    public init() { }

    public func isPressed(_ key: KeyCode) -> Bool {
        pressed.contains(key)
    }

    /// Records a pointer event, then reports it.
    func receive(_ pointer: ScenePointer) {
        switch pointer.phase {
        case .down, .move:
            pointers[pointer.id] = pointer
        case .up:
            // The mouse stays, hovering; a lifted touch is gone.
            pointers[pointer.id] = pointer.kind == .mouse ? pointer : nil
        case .cancel:
            pointers[pointer.id] = nil
        }
        onPointer?(pointer)
    }

    func receive(_ key: KeyEvent) {
        if key.pressed {
            pressed.insert(key.code)
        } else {
            pressed.remove(key.code)
        }
        onKey?(key)
    }

    /// No key-up events follow a lost focus.
    func lostFocus() {
        pressed.removeAll()
    }
}

extension CameraUniforms {

    /// The ray through a point of a view `size` pixels big, from the top
    /// left: from the near plane towards the far one.
    func ray(through point: SIMD2<Float>, size: SIMD2<Float>) -> Ray {
        let width = max(size.x, 1), height = max(size.y, 1)
        let x = point.x / width * 2 - 1, y = 1 - point.y / height * 2
        let inverse = viewProjectionMatrix.inverse ?? .identity
        let near = inverse.projectPoint(SIMD3(x, y, -1))
        let far = inverse.projectPoint(SIMD3(x, y, 1))
        let direction = far - near
        let length = (direction * direction).sum().squareRoot()
        return Ray(origin: near, direction: length > 0 ? direction / length : SIMD3(0, 0, -1))
    }
}
