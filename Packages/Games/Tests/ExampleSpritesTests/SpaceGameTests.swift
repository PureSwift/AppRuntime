import Foundation
import Testing
import DynamicFonts
import DynamicGraphics
@testable import DynamicSprite
import RuntimeNative
import SpriteBaking
@testable import ExampleSprites

/// The example game on the host, with its sprites baked as `guest.py
/// bundle` bakes them, a stand-in font and stand-in sounds: the same
/// frames a guest runs.
@MainActor @Suite(.serialized) struct SpaceGameTests {

    static let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Examples/ExampleSprites/resources")

    func game() async throws -> (SpaceGame, GameModel, SpriteInput) {
        if SpriteAssets.shared.atlasNames.isEmpty {
            let baked = try await SpriteBaker.bake(directory: Self.resources.appendingPathComponent("Sprites"))
            try SpriteAssets.shared.add(baked)
        }
        FontFaceProxy.register(BoxFontFace.self, in: NativeRuntime.shared)
        CountedSound.played = []
        let model = GameModel(), input = SpriteInput()
        let game = SpaceGame(model: model, input: input, audio: HostSceneAudio { CountedSound($0) })
        game.moveToView(ofSize: Vector2(640, 960))
        return (game, model, input)
    }

    func run(_ game: SpaceGame, seconds: Double) {
        for _ in 0 ..< Int(seconds * 30) {
            game.advance(by: .nanoseconds(33_333_333))
        }
    }

    @Test func setsUpTheWorld() async throws {
        let (game, model, _) = try await game()
        #expect(game.ship.parent === game.world)
        #expect(game.world.children.contains { $0 is TileMap || !$0.children.isEmpty })
        let label = try #require(game.scoreLabel, "the host has a font")
        #expect(label.text == "Dodged 0  Hits 0")
        #expect(model.score == "Dodged 0  Hits 0")
    }

    @Test func pausedIsInTheBakedPixelFont() async throws {
        let (game, model, _) = try await game()
        let label = try #require(game.pausedLabel)
        #expect(label.text == "PAUSED" && label.isHidden)
        #expect(label.parent === game.camera)
        // The baked font, not the host's: nearest filtering, 3×5 glyphs at 8 times.
        let font = try #require(SpriteAssets.shared.font(named: "pixel"))
        #expect(label.font?.texture == font.texture)
        #expect(label.fontSize == 40)
        #expect(TextureStore.shared.entries[font.texture.id]?.filtering == .nearest)
        // Six glyphs 3 wide with an advance of 4, at 8 times: 5 × 32 + 24.
        let bounds = try #require(label.localBounds)
        #expect(abs(bounds.width - 184) < 0.001)
        #expect(bounds.height >= 40)

        model.isPaused = true
        game.showPaused()
        #expect(!label.isHidden)
        model.isPaused = false
        game.showPaused()
        #expect(label.isHidden)
    }

    @Test func theFirstRockHitsTheShip() async throws {
        let (game, model, _) = try await game()
        run(game, seconds: 2)
        #expect(model.hits == 1)
        #expect(model.dodged == 0)
        #expect(game.scoreLabel?.text == "Dodged 0  Hits 1")
        #expect(game.world.children.contains { $0 is ParticleEmitter })
        #expect(CountedSound.played == ["Sounds/hit.wav"])
    }

    /// sparks.sks keeps the burst the game used to build by hand.
    @Test func sparksComeFromTheBakedScene() async throws {
        _ = try await game()
        let emitter = try #require(try SpriteAssets.shared.scene(named: "sparks") as? ParticleEmitter)
        #expect(emitter.particleTexture?.id == Texture.named("spark").id)
        #expect(emitter.particleTexture?.textureSize == Texture.named("spark").textureSize)
        #expect(emitter.particleBirthRate == 600 && emitter.numParticlesToEmit == 24)
        #expect(emitter.particleLifetime == 0.5 && emitter.particleLifetimeRange == 0)
        #expect(emitter.particleSpeed == 140 && emitter.particleSpeedRange == 60)
        // SpriteKit keeps 2π as a Double makes it, one ulp from 2 * Float.pi.
        #expect(abs(emitter.emissionAngleRange - 2 * Float.pi) < 1e-5)
        #expect(emitter.particleAlphaSpeed == -2)
        #expect(emitter.particleAlpha == 1 && emitter.particleScale == 1 && emitter.zPosition == 5)
    }

    @Test func theArrowKeysAndAPointerMoveTheShip() async throws {
        let (game, _, input) = try await game()
        input.receive(KeyEvent(code: .left, pressed: true, modifiers: [], isRepeat: false, timestamp: 0))
        run(game, seconds: 0.5)
        // 240 points a second, from the middle of the map.
        #expect(abs(game.ship.position.x - 200) < 2)
        input.receive(KeyEvent(code: .left, pressed: false, modifiers: [], isRepeat: false, timestamp: 0))

        // Held down at the view's left edge: the map's left edge, as the
        // camera shows it, and the camera follows no further.
        input.receive(ScenePointer(id: 0, kind: .mouse, phase: .down, buttons: .primary,
                                   location: Vector2(0, 60), viewLocation: .zero, timestamp: 0))
        run(game, seconds: 1 / 30)
        #expect(game.ship.position.x == 12)
        #expect(game.camera?.position.x == 160)
    }

    @Test func dodgedRocksCount() async throws {
        let (game, model, _) = try await game()
        run(game, seconds: 8)
        // The first hits; the rest fall where the LCG puts them, and
        // those that miss the ship leave the map.
        #expect(model.hits >= 1)
        #expect(model.dodged >= 5)
        #expect(game.scoreLabel?.text == model.score)
    }
}
