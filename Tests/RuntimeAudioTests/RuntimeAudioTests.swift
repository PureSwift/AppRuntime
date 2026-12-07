import Foundation
import Testing
import DynamicAudio
import DynamicFiles
import DynamicRuntime
import RuntimeCore
import RuntimeHost
import RuntimeNative
@testable import RuntimeAudio

/// A platform's mixer kept in memory: it does what it's told at once, and
/// the test says when a voice ends or a stream drains.
final class TestPlatform: AudioPlatform {

    var outputs: [TestOutput] = []

    var decoded: [(source: HostAudioSource, streaming: Bool)] = []

    /// Whether `makeOutput` finds a device.
    var hasDevice = true

    /// What every decode fails with, if anything.
    var failure: AudioError?

    func makeOutput(for output: HostAudioOutput) -> (any PlatformAudioOutput)? {
        guard hasDevice else { return nil }
        let made = TestOutput(owner: output)
        outputs.append(made)
        return made
    }

    func decode(_ source: HostAudioSource, streaming: Bool, completion: @escaping (Result<any PlatformSound, AudioError>) -> Void) {
        decoded.append((source, streaming))
        if let failure {
            completion(.failure(failure))
        } else {
            completion(.success(TestSound()))
        }
    }
}

final class TestSound: PlatformSound {
    let duration = 1.5
    let channels = 1
}

final class TestOutput: PlatformAudioOutput {

    weak var owner: HostAudioOutput?

    var state = AudioOutputState.running

    var calls: [String] = []

    var voices: [TestVoice] = []

    var streams: [TestStream] = []

    var isClosed = false

    init(owner: HostAudioOutput) {
        self.owner = owner
    }

    func resume() { calls.append("resume") }

    func setVolume(_ volume: Float) { calls.append("volume \(volume)") }

    func setMixesWithOthers(_ mixes: Bool) { calls.append("mixes \(mixes)") }

    func play(_ sound: any PlatformSound, volume: Float, pan: Float, rate: Float, loops: Int32,
              finished: @escaping () -> Void) -> (any PlatformVoice)? {
        let voice = TestVoice(sound: sound, volume: volume, pan: pan, rate: rate, loops: loops, finished: finished)
        voices.append(voice)
        return voice
    }

    func makeStream(sampleRate: Int, channels: Int, low: @escaping () -> Void) -> (any PlatformStream)? {
        let stream = TestStream(sampleRate: sampleRate, channels: channels, low: low)
        streams.append(stream)
        return stream
    }

    func close() {
        isClosed = true
    }

    /// The platform's state changes, as an interruption would.
    func change(to state: AudioOutputState) {
        self.state = state
        owner?.stateChanged(state)
    }
}

final class TestVoice: PlatformVoice {

    let sound: any PlatformSound

    var volume: Float

    var pan: Float

    var rate: Float

    let loops: Int32

    var calls: [String] = []

    var isPlaying = true

    private var finished: (() -> Void)?

    init(sound: any PlatformSound, volume: Float, pan: Float, rate: Float, loops: Int32, finished: @escaping () -> Void) {
        self.sound = sound
        self.volume = volume
        self.pan = pan
        self.rate = rate
        self.loops = loops
        self.finished = finished
    }

    func setPaused(_ paused: Bool) { calls.append("paused \(paused)") }

    func setVolume(_ volume: Float) { self.volume = volume }

    func setPan(_ pan: Float) { self.pan = pan }

    func setRate(_ rate: Float) { self.rate = rate }

    func stop() {
        calls.append("stop")
        end()
    }

    /// The sound ran out.
    func end() {
        isPlaying = false
        let finished = self.finished
        self.finished = nil
        finished?()
    }
}

final class TestStream: PlatformStream {

    let sampleRate: Int

    let channels: Int

    let low: () -> Void

    let capacity = 100

    var queuedFrames = 0

    var written: [UInt8] = []

    var isClosed = false

    init(sampleRate: Int, channels: Int, low: @escaping () -> Void) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.low = low
    }

    func write(_ samples: [UInt8]) -> Int {
        let frames = min(samples.count / (channels * 2), capacity - queuedFrames)
        written += samples.prefix(frames * channels * 2)
        queuedFrames += frames
        return frames
    }

    func setPaused(_ paused: Bool) { }

    func setVolume(_ volume: Float) { }

    func clear() { queuedFrames = 0 }

    func close() { isClosed = true }

    /// The audio thread played `frames`.
    func drain(_ frames: Int) {
        queuedFrames = max(queuedFrames - frames, 0)
        if queuedFrames < capacity / 2 {
            low()
        }
    }
}

/// The `AudioOutput` contract through the shared host, driven by the
/// guest's `AudioEngine` in this process. Serialized: `HostAudioOutput`,
/// `HostFiles` and the native runtime are shared.
@Suite(.serialized) final class RuntimeAudioTests {

    let platform = TestPlatform()

    let jobs = Jobs()

    let root: URL

    /// Decodes run when the test says, and answers come back at once.
    final class Jobs: @unchecked Sendable {
        var waiting: [@Sendable () -> Void] = []
        func runAll() {
            let jobs = waiting
            waiting = []
            jobs.forEach { $0() }
        }
    }

    init() throws {
        let manager = Foundation.FileManager.default
        root = manager.temporaryDirectory.appendingPathComponent("RuntimeAudioTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try manager.createDirectory(at: root.appendingPathComponent("Bundle/Sounds"), withIntermediateDirectories: true)
        try Data("RIFF".utf8).write(to: root.appendingPathComponent("Bundle/Sounds/hit.wav"))

        let native = NativeRuntime.shared
        native.capabilities = nil
        try HostFiles.configure(HostFiles.Configuration(directories: [
            .bundle: root.appendingPathComponent("Bundle").path,
        ], work: { $0() }, deliver: { $0() }))
        HostFilesModule.register(in: native)
        HostAudioOutput.reset()
        HostAudioOutput.platform = platform
        let jobs = self.jobs
        HostAudioOutput.work = { jobs.waiting.append($0) }
        HostAudioOutput.deliver = { $0() }
        HostAudioModule.register(in: native)
    }

    deinit {
        HostAudioOutput.reset()
        try? Foundation.FileManager.default.removeItem(at: root)
    }

    /// A sound loaded from the bundle.
    func loaded(_ engine: AudioEngine, streaming: Bool = false) throws -> any Sound {
        var result: Result<any Sound, AudioError>?
        engine.load(.bundle / "Sounds/hit.wav", streaming: streaming) { result = $0 }
        jobs.runAll()
        return try #require(result).get()
    }

    // MARK: The module

    @Test func moduleListsItsContracts() {
        #expect(HostAudioModule.contracts.map(\.name) == [
            "org.pureswift.audio.Output", "org.pureswift.audio.OutputDelegate", "org.pureswift.audio.LoadCallback",
            "org.pureswift.audio.Sound", "org.pureswift.audio.Voice", "org.pureswift.audio.Stream", "org.pureswift.audio.StreamDelegate",
        ])
        #expect(HostAudioModule.contracts.first?.capability == .audio)
        #expect(HostAudioModule.contracts.dropFirst().allSatisfy { $0.capability == nil }, "only the output needs the capability")
        #expect(HostAudioModule.permissionProviders()[.audio]?.status() == .granted, "nothing asks before an app plays sound")
    }

    // MARK: The output

    @Test func theOutputPassesOnItsSettings() throws {
        let engine = AudioEngine()
        #expect(engine.state == .running)
        engine.volume = 3
        engine.mixesWithOthers = true
        engine.resume()
        let output = try #require(platform.outputs.last)
        #expect(output.calls == ["volume 1.0", "mixes true", "resume"])
        #expect(engine.volume == 1)
    }

    @Test func statesReachTheGuestOnceEach() throws {
        let engine = AudioEngine()
        var seen: [AudioOutputState] = []
        engine.onStateChange = { seen.append($0) }
        let output = try #require(platform.outputs.last)
        output.change(to: .interrupted)
        output.change(to: .interrupted)
        output.change(to: .running)
        #expect(seen == [.interrupted, .running])
        #expect(engine.state == .running)
    }

    @Test func withoutADeviceTheOutputIsUnavailable() throws {
        platform.hasDevice = false
        let engine = AudioEngine()
        #expect(engine.state == .unavailable)
        var result: Result<any Sound, AudioError>?
        engine.load(.bundle / "Sounds/hit.wav") { result = $0 }
        #expect(result.map { if case .failure(.unavailable) = $0 { true } else { false } } == true)
        #expect(platform.decoded.isEmpty)
        #expect(throws: AudioError.unavailable) { try engine.makeStream(sampleRate: 22050, channels: 1) }
    }

    @Test func releasingTheEngineClosesTheOutput() throws {
        var engine: AudioEngine? = AudioEngine()
        let output = try #require(platform.outputs.last)
        _ = try loaded(try #require(engine)).identifier()
        let sound = try loaded(try #require(engine))
        _ = engine?.play(sound)
        #expect(HostAudioOutput.voiceCount == 1)
        engine = nil
        #expect(output.isClosed)
        #expect(HostAudioOutput.voiceCount == 0)
    }

    // MARK: Loading

    @Test func soundsDecodeOffTheMainThread() throws {
        let engine = AudioEngine()
        var result: Result<any Sound, AudioError>?
        engine.load(.bundle / "Sounds/hit.wav", streaming: true) { result = $0 }
        #expect(result == nil, "the decode hasn't run")
        #expect(HostAudioOutput.pendingCount == 1)
        jobs.runAll()
        let sound = try #require(result).get()
        #expect(sound.duration() == 1.5 && sound.channels() == 1 && sound.isStreaming())
        #expect(HostAudioOutput.pendingCount == 0)
        let decoded = try #require(platform.decoded.first)
        #expect(decoded.source == .file(path: root.appendingPathComponent("Bundle/Sounds/hit.wav").path))
        #expect(decoded.streaming)
    }

    @Test func loadsFailWithTheirReason() throws {
        let engine = AudioEngine()
        func failure(_ start: (@escaping (Result<any Sound, AudioError>) -> Void) -> Void) -> AudioError? {
            var result: Result<any Sound, AudioError>?
            start { result = $0 }
            jobs.runAll()
            guard case .failure(let error) = result else { return nil }
            return error
        }
        #expect(failure { engine.load(.bundle / "Sounds/miss.wav", completion: $0) } == .notFound)
        #expect(failure { engine.load(.bundle / "Sounds", completion: $0) } == .notFound, "a directory isn't a sound")
        #expect(failure { engine.load(.bundle / "../hit.wav", completion: $0) } == .invalidArgument)
        #expect(failure { engine.decode([], completion: $0) } == .unsupportedFormat)
        platform.failure = .unsupportedFormat
        #expect(failure { engine.decode([1, 2, 3], completion: $0) } == .unsupportedFormat)
        #expect(platform.decoded.map(\.source) == [.data([1, 2, 3])])
    }

    @Test @MainActor func aCancelledLoadThrowsCancelled() async throws {
        let engine = AudioEngine()
        let task = Task { @MainActor in
            try await engine.load(.bundle / "Sounds/hit.wav").identifier()
        }
        while HostAudioOutput.pendingCount == 0 {
            await Task.yield()
        }
        task.cancel()
        var failure: AudioError?
        do {
            _ = try await task.value
        } catch {
            failure = error as? AudioError
        }
        #expect(failure == .cancelled)
        // The decode's late answer has nowhere to go, and nothing breaks.
        jobs.runAll()
    }

    // MARK: Playing

    @Test func argumentsAreClampedOnTheWay() throws {
        let engine = AudioEngine()
        let sound = try loaded(engine)
        let voice = try #require(engine.play(sound, volume: 2, pan: -3, rate: 5, loops: -7))
        let played = try #require(platform.outputs.last?.voices.last)
        #expect(played.volume == 1 && played.pan == -1 && played.rate == 2 && played.loops == -1)
        voice.setVolume(-1)
        voice.setPan(.nan)
        voice.setRate(0.1)
        #expect(played.volume == 0 && played.pan == 0 && played.rate == 0.5)
        voice.setPaused(true)
        #expect(played.calls == ["paused true"])
    }

    @Test func aVoicePlaysToItsEndAfterTheGuestLetsItGo() throws {
        let engine = AudioEngine()
        let sound = try loaded(engine)
        var finished = 0
        engine.play(sound) { finished += 1 }
        #expect(HostAudioOutput.voiceCount == 1)
        let played = try #require(platform.outputs.last?.voices.last)
        #expect(played.calls.isEmpty, "letting the voice go didn't stop it")
        played.end()
        #expect(finished == 1)
        #expect(HostAudioOutput.voiceCount == 0)
    }

    @Test func aStoppedVoiceFinishesAndThenDoesNothing() throws {
        let engine = AudioEngine()
        let sound = try loaded(engine)
        var finished = 0
        let voice = try #require(engine.play(sound) { finished += 1 })
        #expect(voice.isPlaying())
        voice.stop()
        #expect(finished == 1)
        #expect(!voice.isPlaying())
        voice.stop()
        voice.setVolume(0.5)
        let played = try #require(platform.outputs.last?.voices.last)
        #expect(played.calls == ["stop"] && played.volume == 1)
        #expect(finished == 1)
    }

    @Test func aStreamingSoundPlaysOnceAtATime() throws {
        let engine = AudioEngine()
        let music = try loaded(engine, streaming: true)
        let first = try #require(engine.play(music, loops: -1))
        #expect(engine.play(music) == nil)
        first.stop()
        #expect(engine.play(music) != nil)
        let effect = try loaded(engine)
        #expect(engine.play(effect) != nil && engine.play(effect) != nil, "an effect plays as often as asked")
    }

    @Test func voicesStopAtTheLimit() throws {
        HostAudioOutput.maximumVoices = 2
        let engine = AudioEngine()
        let sound = try loaded(engine)
        #expect(engine.play(sound) != nil)
        #expect(engine.play(sound) != nil)
        #expect(engine.play(sound) == nil)
        platform.outputs.last?.voices.first?.end()
        #expect(engine.play(sound) != nil)
    }

    @Test @MainActor func playingToTheEndWaitsForIt() async throws {
        let engine = AudioEngine()
        let sound = try loaded(engine)
        let platform = self.platform
        let ended = Task { @MainActor in
            await engine.playToEnd(sound, pan: 0.5)
        }
        while platform.outputs.last?.voices.isEmpty != false {
            await Task.yield()
        }
        let played = try #require(platform.outputs.last?.voices.last)
        #expect(played.pan == 0.5)
        played.end()
        #expect(await ended.value)
    }

    // MARK: Streams

    @Test func streamsTakeOnlyTheirFormat() throws {
        let engine = AudioEngine()
        #expect(throws: AudioError.invalidArgument) { try engine.makeStream(sampleRate: 4000, channels: 1) }
        #expect(throws: AudioError.invalidArgument) { try engine.makeStream(sampleRate: 22050, channels: 3) }
        let stream = try engine.makeStream(sampleRate: 22050, channels: 2)
        let made = try #require(platform.outputs.last?.streams.last)
        #expect(made.sampleRate == 22050 && made.channels == 2)
        #expect(stream.write(PCMBuffer(channels: 1, samples: [1, 2])) == 0, "a mono buffer for a stereo stream")
        #expect(stream.write(PCMBuffer(channels: 2, samples: [1, -2, 0x0102])) == 1, "the half frame is left")
        #expect(made.written == [1, 0, 0xFE, 0xFF])
        #expect(stream.stream.write([1, 2, 3, 4, 5]) == 1, "only whole frames reach the platform")
        #expect(stream.queuedFrames == 2 && stream.capacity == 100)
    }

    @Test func aStreamAsksOnceEachTimeItRunsLow() throws {
        let engine = AudioEngine()
        let stream = try engine.makeStream(sampleRate: 8000, channels: 1)
        let made = try #require(platform.outputs.last?.streams.last)
        var asked: [Int] = []
        stream.onNeedsFrames = { asked.append($0) }
        stream.write(PCMBuffer(channels: 1, samples: Array(repeating: 7, count: 90)))
        made.drain(20)
        #expect(asked.isEmpty, "70 of 100 queued")
        made.drain(30)
        made.drain(10)
        #expect(asked == [60], "asked once, for what fills it")
        stream.write(PCMBuffer(channels: 1, samples: [1]))
        made.drain(1)
        #expect(asked == [60, 70], "and again after a write")
    }

    @Test @MainActor func writingAllOfABufferWaitsForRoom() async throws {
        let engine = AudioEngine()
        let stream = try engine.makeStream(sampleRate: 8000, channels: 1)
        let made = try #require(platform.outputs.last?.streams.last)
        let buffer = PCMBuffer(channels: 1, samples: (0..<250).map { Int16($0) })
        let done = Task { @MainActor in
            await stream.write(buffer)
        }
        while made.queuedFrames < 100 {
            await Task.yield()
        }
        made.drain(100)
        made.drain(100)
        await done.value
        #expect(made.written.count == 500)
        #expect(made.written.suffix(2) == [249, 0])
    }

    @Test func releasingAStreamClosesIt() throws {
        let engine = AudioEngine()
        var stream: PCMStream? = try engine.makeStream(sampleRate: 8000, channels: 1)
        let made = try #require(platform.outputs.last?.streams.last)
        #expect(stream != nil)
        stream = nil
        #expect(made.isClosed)
    }
}
