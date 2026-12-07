import Testing
import DynamicAudio
import RuntimeAudio
import RuntimeNative
import SpriteCore
import SpriteGraph
@testable import DynamicSprite

/// A platform that plays nothing: it writes down what it decodes and plays,
/// and the test says when a voice ends.
final class RecordingAudio: AudioPlatform {

    final class Output: PlatformAudioOutput {

        let platform: RecordingAudio

        init(_ platform: RecordingAudio) {
            self.platform = platform
        }

        var state: AudioOutputState { .running }

        func resume() {}

        func setVolume(_ volume: Float) {}

        func setMixesWithOthers(_ mixes: Bool) {}

        func play(_ sound: any PlatformSound, volume: Float, pan: Float, rate: Float, loops: Int32,
                  finished: @escaping () -> Void) -> (any PlatformVoice)? {
            let voice = Voice(volume: volume, pan: pan, rate: rate, loops: loops, finished: finished)
            platform.voices.append(voice)
            return voice
        }

        func makeStream(sampleRate: Int, channels: Int, low: @escaping () -> Void) -> (any PlatformStream)? { nil }

        func close() {}
    }

    final class Sound: PlatformSound {
        let duration = 0.5
        let channels = 1
    }

    final class Voice: PlatformVoice {

        var volume: Float, pan: Float, rate: Float

        let loops: Int32

        var isPaused = false

        var isStopped = false

        private var finished: (() -> Void)?

        init(volume: Float, pan: Float, rate: Float, loops: Int32, finished: @escaping () -> Void) {
            self.volume = volume
            self.pan = pan
            self.rate = rate
            self.loops = loops
            self.finished = finished
        }

        var isPlaying: Bool { finished != nil && !isPaused }

        func setPaused(_ paused: Bool) { isPaused = paused }

        func setVolume(_ volume: Float) { self.volume = volume }

        func setPan(_ pan: Float) { self.pan = pan }

        func setRate(_ rate: Float) { self.rate = rate }

        func stop() {
            isStopped = true
            end()
        }

        /// It played to its end.
        func end() {
            let finished = self.finished
            self.finished = nil
            finished?()
        }
    }

    var decoded: [HostAudioSource] = []

    var voices: [Voice] = []

    func makeOutput(for output: HostAudioOutput) -> (any PlatformAudioOutput)? {
        Output(self)
    }

    func decode(_ source: HostAudioSource, streaming: Bool, completion: @escaping (Result<any PlatformSound, AudioError>) -> Void) {
        decoded.append(source)
        completion(source == .file(path: "/bundle/missing.wav") ? .failure(.notFound) : .success(Sound()))
    }
}

/// `HostSceneAudio` through a real `AudioEngine` and the audio host, over
/// a platform that writes down what it's asked.
@MainActor @Suite(.serialized) final class EngineSoundTests {

    let platform = RecordingAudio()

    /// Decodes wait until the test runs them.
    nonisolated(unsafe) static var jobs: [@Sendable () -> Void] = []

    let engine: AudioEngine

    let audio: HostSceneAudio

    let scene = SpriteScene(size: Vector2(200, 100))

    init() {
        let native = NativeRuntime.shared
        native.capabilities = nil
        HostAudioOutput.reset()
        HostAudioOutput.platform = platform
        HostAudioOutput.findFile = { _, path in "/bundle/" + path }
        Self.jobs = []
        HostAudioOutput.work = { EngineSoundTests.jobs.append($0) }
        HostAudioOutput.deliver = { $0() }
        HostAudioModule.register(in: native)
        engine = AudioEngine()
        audio = HostSceneAudio(engine: engine)
        scene.audioOutput = audio
    }

    deinit {
        HostAudioOutput.reset()
    }

    func load() {
        let jobs = Self.jobs
        Self.jobs = []
        jobs.forEach { $0() }
    }

    func frame() {
        scene.advance(by: .milliseconds(16))
    }

    func node(_ fileName: String = "Sounds/hit.wav", pan: Float = 0) -> AudioNode {
        let node = AudioNode(fileNamed: fileName)
        node.isPositional = false
        node.autoplayLooped = false
        node.stereoPan = pan
        scene.addChild(node)
        node.play()
        return node
    }

    @Test func aStartBeforeItsFileLoadsPlaysOnceItHas() throws {
        _ = node(pan: 0.5)
        frame()
        #expect(Self.jobs.count == 1)
        #expect(platform.voices.isEmpty, "the file hasn't loaded")
        load()
        #expect(platform.decoded == [.file(path: "/bundle/Sounds/hit.wav")])
        let voice = try #require(platform.voices.first)
        #expect(voice.pan == 0.5)
        #expect(voice.loops == 0)

        // A second node with the same file: loaded already, so it plays
        // at once.
        _ = node(pan: -1)
        frame()
        #expect(Self.jobs.isEmpty && platform.decoded.count == 1)
        #expect(platform.voices.map(\.pan) == [0.5, -1])
    }

    @Test func volumePanAndRateFollowTheNode() throws {
        let hit = node()
        frame()
        load()
        hit.volume = 0.25
        hit.stereoPan = -0.75
        hit.playbackRate = 1.5
        frame()
        let voice = try #require(platform.voices.first)
        #expect(voice.volume == 0.25 && voice.pan == -0.75 && voice.rate == 1.5)
    }

    @Test func anEndingStopsTheNode() throws {
        let hit = node()
        frame()
        load()
        try #require(platform.voices.first).end()
        frame()
        #expect(hit.state == .stopped)
    }

    @Test func aLoopingNodeLoopsUntilItLeaves() throws {
        let theme = AudioNode(fileNamed: "Sounds/theme.mp3")
        theme.isPositional = false
        scene.addChild(theme)
        frame()
        load()
        let voice = try #require(platform.voices.first)
        #expect(voice.loops == -1)
        theme.removeFromParent()
        frame()
        #expect(voice.isStopped)
        #expect(HostAudioOutput.voiceCount == 0)
    }

    @Test func pausingAndRestarting() throws {
        let hit = node()
        frame()
        load()
        let first = try #require(platform.voices.first)
        hit.pause()
        frame()
        #expect(first.isPaused)
        hit.play()
        frame()
        #expect(!first.isPaused)
        #expect(platform.voices.count == 1)

        hit.stop()
        frame()
        #expect(first.isStopped)
        hit.play()
        frame()
        #expect(platform.voices.count == 2, "a new start is a new voice")
        #expect(hit.state == .playing, "the stopped voice's ending doesn't count")
    }

    @Test func aStartThatLeavesBeforeItsFileLoadsNeverPlays() {
        let hit = node()
        frame()
        hit.removeFromParent()
        frame()
        load()
        #expect(platform.voices.isEmpty)
    }

    @Test func aFileThatDoesntLoadIsSilent() {
        _ = node("missing.wav")
        frame()
        load()
        frame()
        #expect(platform.voices.isEmpty)
        #expect(platform.decoded.count == 1)
    }
}
