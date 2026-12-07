import DynamicRuntime
import DynamicGraphics
import DynamicFonts
import DynamicSprite
import SpriteCore
import SpriteGraph
import SpritePhysics
// Guest builds call the frontend `SwiftUI`; host builds of this package
// can't, since Apple's SDK has one. A guest package just says `import SwiftUI`.
#if canImport(DynamicSwiftUI)
import DynamicSwiftUI
#else
import SwiftUI
#endif

/// The example sprite game (Contracts/Sprites.md): rocks fall through
/// space, and the ship dodges them, moved by the arrow keys or by a pointer
/// held down on the view. swift-sprite's engine runs in the guest and
/// draws with OpenGL ES 2.0 on a surface.
///
/// - Sprites come from `resources/Sprites`, baked by `guest.py bundle` and
///   loaded before the game starts: an atlas, a Tiled map as the
///   background, and a BMFont pixel font.
/// - Rocks are spawned by actions and fall under gravity; physics contacts
///   find the ones that hit the ship.
/// - A hit plays a sound through `HostSceneAudio`, panned toward where it
///   happened in the view, and throws sparks.
/// - The score is a label in a host font, and SwiftUI text beside the view.
///   "PAUSED" is in the pixel font, which needs no host.
/// - The camera follows the ship across a map twice the view's width.

// MARK: - Model

/// What the SwiftUI around the game shows. The game and the views both
/// use it on the main thread, so host builds, whose nodes are on the main
/// actor, may hand it to the game.
@Observable
final class GameModel: @unchecked Sendable {

    enum Assets: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    var assets: Assets = .loading

    var dodged = 0

    var hits = 0

    var isPaused = false

    var score: String { "Dodged \(dodged)  Hits \(hits)" }
}

// MARK: - Game

final class SpaceGame: SpriteScene {

    static let viewSize = Vector2(320, 480)

    /// The map's size: twice the view's width.
    static let worldSize = Vector2(640, 480)

    static let shipCategory = PhysicsCategory(bit: 0)

    static let rockCategory = PhysicsCategory(bit: 1)

    /// Points a second the arrow keys move the ship.
    static let shipSpeed: Float = 240

    let model: GameModel

    let input: SpriteInput

    let ship = Node()

    let world = Node()

    let audio: HostSceneAudio

    var scoreLabel: SpriteGraph.Label?

    /// Over the view while the game is paused, in the baked pixel font.
    var pausedLabel: SpriteGraph.Label?

    /// Where rocks fall from, a fixed sequence: the first falls on the
    /// ship where it starts, and the rest across the map.
    var seed: UInt32 = 1

    var rockCount = 0

    var isSetUp = false

    /// - Parameter audio: What plays the sounds: the host's players, or a
    ///   test's stand-ins.
    init(model: GameModel, input: SpriteInput, audio: HostSceneAudio = HostSceneAudio()) {
        self.model = model
        self.input = input
        self.audio = audio
        super.init(size: Self.viewSize)
        scaleMode = .aspectFit
        backgroundColor = Color(red: 0.05, green: 0.05, blue: 0.12)
        physicsWorld.gravity = Vector2(0, -400)
        physicsWorld.onContactBegin = { contact in
            self.contact(contact)
        }
    }

    override func didMove(toViewOfSize size: Vector2) {
        guard !isSetUp else { return }
        isSetUp = true
        audioOutput = audio
        addChild(world)

        if let background = SpriteAssets.shared.tileMap(named: "level") {
            background.zPosition = -10
            world.addChild(background)
        }

        let sprite = Sprite(texture: .named("ship"))
        ship.addChild(sprite)
        ship.name = "ship"
        ship.position = Vector2(Self.worldSize.x / 2, 60)
        let body = PhysicsBody(rectangleOf: Vector2(18, 18))
        body.affectedByGravity = false
        body.categoryBitMask = Self.shipCategory
        body.contactTestBitMask = Self.rockCategory
        // An empty mask makes it a sensor: rocks pass through.
        body.collisionBitMask = .none
        ship.physicsBody = body
        world.addChild(ship)

        let camera = Camera()
        addChild(camera)
        self.camera = camera
        // Sounds pan by where they are in the view.
        listener = camera
        followShip()

        if let face = Typeface.system(size: 14, weight: .bold, scale: 2) {
            let label = SpriteGraph.Label(text: model.score, font: .typeface(face), fontSize: face.size)
            label.horizontalAlignmentMode = .left
            label.position = Vector2(-Self.viewSize.x / 2 + 8, Self.viewSize.y / 2 - 24)
            label.zPosition = 10
            camera.addChild(label)
            scoreLabel = label
        }

        // swift-sprite's debug font as a BMFont: 3×5 pixels, drawn 8 times
        // as large, with nearest filtering.
        let pixel = BitmapFont.named("pixel")
        let paused = SpriteGraph.Label(text: "PAUSED", font: pixel, fontSize: pixel.size * 8)
        paused.verticalAlignmentMode = .center
        paused.zPosition = 10
        paused.isHidden = !model.isPaused
        camera.addChild(paused)
        pausedLabel = paused

        run(.repeatForever(.sequence([
            .run { _ in self.spawnRock() },
            .wait(for: .milliseconds(700)),
        ])))
    }

    override func update(_ deltaTime: Duration) {
        let (whole, attoseconds) = deltaTime.components
        let seconds = Float(Double(whole) + Double(attoseconds) * 1e-18)
        var x = ship.position.x
        if input.isPressed(.left) { x -= Self.shipSpeed * seconds }
        if input.isPressed(.right) { x += Self.shipSpeed * seconds }
        for pointer in input.pointers.values where pointer.phase != .up && (pointer.kind != .mouse || !pointer.buttons.isEmpty) {
            x = pointer.location.x
        }
        ship.position.x = min(max(x, 12), Self.worldSize.x - 12)
    }

    override func didSimulatePhysics() {
        for rock in world.children where rock.name == "rock" && rock.position.y < -20 {
            rock.removeFromParent()
            model.dodged += 1
            showScore()
        }
        followShip()
    }

    /// The camera keeps the ship in view without showing past the map.
    func followShip() {
        let half = Self.viewSize.x / 2
        camera?.position = Vector2(min(max(ship.position.x, half), Self.worldSize.x - half), Self.viewSize.y / 2)
    }

    func spawnRock() {
        let x: Float
        if rockCount == 0 {
            x = Self.worldSize.x / 2
        } else {
            // A small LCG: the same rocks on every run.
            seed = seed &* 1_664_525 &+ 1_013_904_223
            x = 20 + Float(seed >> 8) / Float(1 << 24) * (Self.worldSize.x - 40)
        }
        rockCount += 1
        let rock = Sprite(texture: .named("rock"))
        rock.name = "rock"
        rock.position = Vector2(x, Self.worldSize.y + 20)
        let body = PhysicsBody(circleOfRadius: 9)
        body.categoryBitMask = Self.rockCategory
        // The ship's sensor sees only what would collide with it, and
        // being a sensor, it lets the rock through.
        body.collisionBitMask = Self.shipCategory
        body.contactTestBitMask = Self.shipCategory
        body.velocity = Vector2(0, -60)
        rock.physicsBody = body
        world.addChild(rock)
    }

    func contact(_ contact: PhysicsContact) {
        guard let a = contact.bodyA.node, let b = contact.bodyB.node else { return }
        let rock = a.name == "rock" ? a : b
        guard rock.name == "rock" else { return }
        // Counted once: it leaves at the next frame's actions.
        rock.name = "hit"
        rock.run(.removeFromParent())
        model.hits += 1
        showScore()
        sparks(at: rock.position)

        let sound = AudioNode(fileNamed: "Sounds/hit.wav")
        sound.position = rock.position
        // Panned by its place across the view, and no quieter for it.
        sound.referenceDistance = Self.worldSize.x
        sound.autoplayLooped = false
        world.addChild(sound)
        sound.play()
        sound.run(.sequence([.wait(for: .seconds(1)), .removeFromParent()]))
    }

    /// A burst from `sparks.sks`, which Scripts/make-example-sparks.swift
    /// writes with SpriteKit and sprite-bake bakes.
    func sparks(at position: Vector2) {
        // Baked and checked with the sprites: a failure here is a bug, as a
        // missing Texture.named is.
        guard let emitter = try? SpriteAssets.shared.scene(named: "sparks") else {
            fatalError("No sparks scene: were the sprites loaded?")
        }
        emitter.position = position
        world.addChild(emitter)
        emitter.run(.sequence([.wait(for: .seconds(1)), .removeFromParent()]))
    }

    func showScore() {
        scoreLabel?.text = model.score
    }

    /// Shows "PAUSED" while the model says so. A paused view doesn't
    /// advance the scene, so the view's button calls this.
    func showPaused() {
        pausedLabel?.isHidden = !model.isPaused
    }
}

// MARK: - Views

struct ContentView: View {

    let model: GameModel

    let game: SpaceGame

    let input: SpriteInput

    var body: some View {
        VStack(spacing: 12) {
            switch model.assets {
            case .loading:
                Text("Loading sprites…")
            case let .failed(message):
                Text("The sprites didn't load: \(message)")
            case .loaded:
                SpriteView(scene: game, isPaused: model.isPaused, input: input)
                    .frame(height: 480)
                Text(model.score)
                    .accessibilityIdentifier("score")
                Button(model.isPaused ? "Resume" : "Pause") {
                    model.isPaused.toggle()
                    onSceneActor { game.showPaused() }
                }
            }
        }
        .padding()
    }
}

struct ExampleSpritesApp: App {

    let model = GameModel()

    let input = SpriteInput()

    let game: SpaceGame

    init() {
        let model = self.model, input = self.input
        game = onSceneActor { SpaceGame(model: model, input: input) }
        SpriteAssets.shared.load { result in
            switch result {
            case .success:
                model.assets = .loaded
            case let .failure(error):
                model.assets = .failed(Self.describe(error))
            }
        }
    }

    /// Which file it was: Embedded Swift can't print an error.
    static func describe(_ error: SpriteAssets.Error) -> String {
        switch error {
        case let .file(path, _): "couldn't read \(path)"
        case let .image(path, _): "\(path) isn't a PNG it can read"
        case let .index(path, _): "\(path) is damaged"
        case let .missingImage(index, image): "\(index) names \(image), which isn't there"
        case let .regionOutside(index, region): "\(index) puts \(region) outside its image"
        case let .scene(path, _): "\(path) is damaged or names what isn't there"
        }
    }

    var body: some AppScene {
        WindowGroup {
            ContentView(model: model, game: game, input: input)
        }
    }
}

/// The app's entry point. The host calls it once after loading the slice.
@_expose(wasm, "rt_main")
@c(rt_main)
public func exampleSpritesMain() -> rt_status {
    Runtime.main { ExampleSpritesApp.run() }
}
