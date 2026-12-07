import Testing
import SpriteCore
import SpriteGraph
@testable import DynamicSprite

/// A sound that writes down what it's told, and finishes when told to.
final class ScriptedSound: HostSceneAudio.Sound {

    let fileName: String

    var calls: [String] = []

    var volume: Float = 1

    var pan: Float = 0

    var rate: Float = 1

    var numberOfLoops = 0

    var onFinish: (() -> Void)?

    init(_ fileName: String) {
        self.fileName = fileName
    }

    func play() { calls.append("play \(numberOfLoops)") }

    func pause() { calls.append("pause") }

    func stop() { calls.append("stop") }

    func finish() { onFinish?() }
}

@MainActor @Suite struct HostSceneAudioTests {

    /// The audio, and the sounds it made, by file.
    @MainActor final class Rig {

        var sounds: [String: ScriptedSound] = [:]

        lazy var audio = HostSceneAudio { [unowned self] fileName in
            let sound = ScriptedSound(fileName)
            self.sounds[fileName] = sound
            return sound
        }
    }

    func scene(_ rig: Rig) -> (SpriteScene, AudioNode) {
        let scene = SpriteScene(size: Vector2(200, 100))
        scene.audioOutput = rig.audio
        let node = AudioNode(fileNamed: "theme.mp3")
        node.isPositional = false
        scene.addChild(node)
        return (scene, node)
    }

    func frame(_ scene: SpriteScene) {
        scene.advance(by: .milliseconds(16))
    }

    @Test func aLoopingNodePlaysUntilItLeaves() throws {
        let rig = Rig()
        let (scene, node) = scene(rig)
        node.volume = 0.5
        node.playbackRate = 2
        frame(scene)
        let sound = try #require(rig.sounds["theme.mp3"])
        #expect(sound.calls == ["play -1"])
        #expect(sound.volume == 0.5 && sound.rate == 2)

        frame(scene)
        #expect(sound.calls == ["play -1"])

        node.removeFromParent()
        frame(scene)
        #expect(sound.calls == ["play -1", "stop"])
        #expect(rig.audio.playerCount == 0)
        #expect(sound.onFinish == nil)
    }

    @Test func aNodeThatNeverPlaysHasNoPlayer() {
        let rig = Rig()
        let (scene, node) = scene(rig)
        node.autoplayLooped = false
        frame(scene)
        #expect(rig.sounds.isEmpty)
        #expect(rig.audio.playerCount == 0)
    }

    @Test func pausesResumesAndRestarts() throws {
        let rig = Rig()
        let (scene, node) = scene(rig)
        frame(scene)
        let sound = try #require(rig.sounds["theme.mp3"])

        node.pause()
        frame(scene)
        frame(scene)
        node.play()
        frame(scene)
        #expect(sound.calls == ["play -1", "pause", "play -1"])

        node.stop()
        frame(scene)
        node.play()
        frame(scene)
        #expect(sound.calls == ["play -1", "pause", "play -1", "stop", "play -1"])
    }

    @Test func aSoundThatEndsStopsItsNode() throws {
        let rig = Rig()
        let (scene, node) = scene(rig)
        node.autoplayLooped = false
        node.play()
        frame(scene)
        let sound = try #require(rig.sounds["theme.mp3"])
        #expect(sound.calls == ["play 0"])
        #expect(node.state == .playing)

        sound.finish()
        frame(scene)
        #expect(node.state == .stopped)

        // Started again: the earlier ending doesn't count.
        node.play()
        frame(scene)
        #expect(node.state == .playing)
        #expect(sound.calls == ["play 0", "stop", "play 0"])
        frame(scene)
        #expect(node.state == .playing)
    }

    @Test func positionalSoundGetsQuieterWithDistance() throws {
        let rig = Rig()
        let (scene, node) = scene(rig)
        let listener = Node()
        scene.addChild(listener)
        scene.listener = listener
        node.isPositional = true
        node.referenceDistance = 10
        node.position = Vector2(40, 0)
        frame(scene)
        let sound = try #require(rig.sounds["theme.mp3"])
        #expect(abs(sound.volume - 0.25) < 0.0001)
    }

    @Test func panFollowsTheNodeAndItsSide() throws {
        let rig = Rig()
        let (scene, node) = scene(rig)
        node.stereoPan = -0.5
        frame(scene)
        let sound = try #require(rig.sounds["theme.mp3"])
        #expect(sound.pan == -0.5)

        // Right of the listener by a quarter of the scene's width: half
        // way to the right.
        let listener = Node()
        scene.addChild(listener)
        scene.listener = listener
        node.stereoPan = 0
        node.isPositional = true
        node.referenceDistance = 100
        node.position = Vector2(50, 0)
        frame(scene)
        #expect(abs(sound.pan - 0.5) < 0.0001)
    }
}
