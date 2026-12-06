//
//  SpriteInput.swift
//  DynamicSprite
//

import DynamicGraphics
import SpriteCore
import SpriteGraph

/// A pointer over a scene: a `PointerEvent` with its place in the scene.
public struct ScenePointer: Equatable, Sendable {

    /// Names one pointer from `down` to `up` or `cancel`; the mouse is 0.
    public var id: Int32

    public var kind: PointerKind

    public var phase: PointerPhase

    public var buttons: PointerButtons

    /// Where it is in the scene's coordinates, through the scene's scale
    /// mode, anchor point and camera, as `SKNode.location(in:)` gives it.
    public var location: Vector2

    /// Where it is in the view, in pixels from the top left.
    public var viewLocation: Vector2

    /// Nanoseconds on the `Clock.now()` timeline.
    public var timestamp: Int64

    public init(id: Int32, kind: PointerKind, phase: PointerPhase, buttons: PointerButtons,
                location: Vector2, viewLocation: Vector2, timestamp: Int64) {
        self.id = id
        self.kind = kind
        self.phase = phase
        self.buttons = buttons
        self.location = location
        self.viewLocation = viewLocation
        self.timestamp = timestamp
    }
}

/// The input of a `SpriteView`'s surface, for a game to read each frame, or
/// to be told of as it comes.
///
/// ```swift
/// final class Game: SpriteScene {
///     let input: SpriteInput
///
///     override func update(_ deltaTime: Duration) {
///         if input.isPressed(.left) { ship.position.x -= 4 }
///     }
/// }
///
/// SpriteView(scene: game, input: input)
/// ```
///
/// Keys go to the surface with focus: a click or tap on it gives it focus.
/// Losing focus lets go of every key.
///
/// The host reports input on the main thread, where a game reads it, so
/// it's `Sendable` for views to hold in host builds, whose nodes are on the
/// main actor.
public final class SpriteInput: @unchecked Sendable {

    /// A pointer went down, moved, went up, or was cancelled.
    public var onPointer: SceneAction<ScenePointer>?

    /// A key went down or up.
    public var onKey: SceneAction<KeyEvent>?

    /// The pointers in contact, and the mouse wherever it last was, by ID.
    public private(set) var pointers: [Int32: ScenePointer] = [:]

    /// The keys held.
    private var pressed: Set<KeyCode> = []

    public init() { }

    public func isPressed(_ key: KeyCode) -> Bool {
        pressed.contains(key)
    }

    /// Records a pointer event at its scene location, then reports it.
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
        if let onPointer {
            onSceneActor { onPointer(pointer) }
        }
    }

    func receive(_ key: KeyEvent) {
        if key.pressed {
            pressed.insert(key.code)
        } else {
            pressed.remove(key.code)
        }
        if let onKey {
            onSceneActor { onKey(key) }
        }
    }

    /// No key-up events follow a lost focus.
    func lostFocus() {
        pressed.removeAll()
    }
}

extension ScenePointer {

    /// The event at its place in `scene`, which converts from the viewport it
    /// last drew.
    init(_ event: PointerEvent, in scene: SpriteGraph.Scene) {
        let view = Vector2(event.x, event.y)
        let location = onSceneActor { scene.convertPoint(fromView: view) }
        self.init(id: event.id, kind: event.kind, phase: event.phase, buttons: event.buttons,
                  location: location, viewLocation: view, timestamp: event.timestamp)
    }
}
