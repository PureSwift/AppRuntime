import DynamicGraphics
import DynamicScene
import SceneCore
import SceneGraph
import ScenePhysics
import SwiftMath

// The scene, in a file that doesn't import SwiftUI, whose `Scene` is
// another type.

/// Turns a node about its y axis, each update.
final class Spin: SceneSystem {

    let node: Node

    /// Radians a second.
    let speed: Float

    init(_ node: Node, speed: Float) {
        self.node = node
        self.speed = speed
    }

    func update(_ scene: Scene, by delta: Duration) {
        let (seconds, attoseconds) = delta.components
        node.eulerAngles.y += speed * (Float(seconds) + Float(attoseconds) * 1e-18)
    }
}

/// The example's scene: the baked ship turning over a floor, in a ring of
/// crates, under a sun. The crates are bodies in the scene's physics world,
/// on the floor's: a tap on a crate makes it hop, and it falls back. A tap
/// on the ship makes it pulse.
final class Showcase {

    static let crateCount = 6

    /// A crate's half width.
    static let crateHalf: Float = 0.25

    /// How fast a tapped crate goes up, in meters a second, and turns about
    /// its y axis, in radians a second.
    static let hop: Float = 4
    static let hopTurn: Float = 3

    /// How far a pointer may move between down and up and still tap: past
    /// it, it was turning the camera.
    static let tapSlop: Float = 12

    let scene = Scene()

    /// The ship's nodes, from `ship.scene`, under one node to turn.
    let ship = Node(name: "ship")

    let crates: [Node]

    /// Taps that hit the ship or a crate.
    private(set) var taps = 0

    /// Where each pointer went down, to tell a tap from a drag.
    private var downs: [Int32: SIMD2<Float>] = [:]

    /// - Parameter model: The baked ship, whose nodes move into this scene.
    init(ship model: Scene) {
        scene.background = .color([0.04, 0.05, 0.09, 1])
        for child in model.rootNode.children {
            ship.addChild(child)
        }
        ship.position = [0, 0.7, 0]

        let floor = Material()
        floor.diffuse = .color([0.32, 0.34, 0.38, 1])
        let ground = Geometry.floor(width: 10, length: 10)
        ground.materials = [floor]

        var crates: [Node] = []
        for index in 0 ..< Self.crateCount {
            let angle = Float(index) / Float(Self.crateCount) * 2 * .pi
            let paint = Material()
            paint.diffuse = .color([0.35 + 0.1 * Float(index), 0.55, 0.9 - 0.1 * Float(index), 1])
            let box = Geometry.box(width: 2 * Self.crateHalf, height: 2 * Self.crateHalf, length: 2 * Self.crateHalf)
            box.materials = [paint]
            let crate = Node(name: "crate \(index)", geometry: box)
            crate.position = [2.4 * Math.sin(angle), Self.crateHalf, 2.4 * Math.cos(angle)]
            crates.append(crate)
        }
        self.crates = crates

        let sun = Light(LightDescriptor(kind: .directional, intensity: 1000))
        let sky = Light(LightDescriptor(kind: .ambient, intensity: 250))
        let ship = self.ship
        scene.rootNode.addChildren {
            Node(name: "camera").camera(Camera()).positioned(at: [0, 2.4, 6]).looking(at: [0, 0.4, 0])
            Node(name: "sun").light(sun).positioned(at: [2, 5, 3]).looking(at: .zero)
            Node(name: "sky").light(sky)
            Node(name: "floor", geometry: ground)
            ship
        }
        for crate in crates {
            scene.rootNode.addChild(crate)
        }
        scene.systems.append(Spin(ship, speed: 0.8))

        // The floor is a slab whose top is the floor's plane; the crates
        // stand on it.
        let world = scene.physicsWorld
        scene.rootNode.childNode(named: "floor")!.makePhysicsBody(
            in: world, type: .static, shape: .box(halfExtents: [5, 0.1, 5], center: [0, -0.1, 0]))
        for crate in crates {
            crate.makePhysicsBody(in: world, type: .dynamic,
                                  shape: .box(halfExtents: SIMD3(repeating: Self.crateHalf)))
        }
    }

    /// A pointer over the view: one that goes down and up in about the same
    /// place taps what's under it. Returns whether it hit the ship or a
    /// crate.
    @discardableResult
    func pointer(_ pointer: ScenePointer) -> Bool {
        switch pointer.phase {
        case .down:
            downs[pointer.id] = pointer.location
            return false
        case .move:
            return false
        case .cancel:
            downs[pointer.id] = nil
            return false
        case .up:
            guard let down = downs.removeValue(forKey: pointer.id) else { return false }
            let moved = pointer.location - down
            guard (moved * moved).sum() <= Self.tapSlop * Self.tapSlop else { return false }
            for hit in pointer.hits {
                if let node = tappable(hit.node) {
                    if node === ship {
                        pulse(node)
                    } else {
                        hop(node)
                    }
                    taps += 1
                    return true
                }
            }
            return false
        }
    }

    /// The ship or crate a node is part of.
    private func tappable(_ node: Node) -> Node? {
        if crates.contains(where: { $0 === node }) {
            return node
        }
        var ancestor: Node? = node
        while let current = ancestor {
            if current === ship {
                return ship
            }
            ancestor = current.parent
        }
        return nil
    }

    /// Throws a crate up, turning, from wherever it is.
    private func hop(_ crate: Node) {
        guard let body = crate.physicsBody else { return }
        body.linearVelocity = [0, Self.hop, 0]
        body.angularVelocity = [0, Self.hopTurn, 0]
    }

    private func pulse(_ node: Node) {
        node.runAction(.sequence([.scale(to: 1.3, duration: .milliseconds(120)),
                                  .scale(to: 1, duration: .milliseconds(160))]), forKey: "pulse")
    }
}
