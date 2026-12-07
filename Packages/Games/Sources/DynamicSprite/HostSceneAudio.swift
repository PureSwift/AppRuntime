//
//  HostSceneAudio.swift
//  DynamicSprite
//

import DynamicAudio
import DynamicFiles
import SpriteGraph

/// Plays a scene's audio nodes through the host's `AudioEngine`: set it as
/// the scene's `audioOutput`, and keep it.
///
/// ```swift
/// let audio = HostSceneAudio()
/// scene.audioOutput = audio
/// scene.addChild(AudioNode(fileNamed: "Sounds/theme.mp3"))
/// ```
///
/// - A node's file name is a path in the app's bundle (`.bundle`). Each
///   file is loaded once, the first time a node plays it, and kept; a
///   start before it has loaded plays once it has.
/// - Each start of a node is a voice of its own, stopped when the node
///   stops or leaves the scene.
/// - Volume, after the scene's distance falloff, stereo pan, from the
///   node's `stereoPan` and its place beside the listener, and playback
///   rate follow the node each frame. A node that doesn't loop plays once
///   each time it's started, and the scene hears when it ends.
/// - Without the host's audio (no `audio` capability, or a host without
///   the contract) it's silent.
public final class HostSceneAudio: SceneAudioOutput {

    /// What a node plays through: the engine's voices, or a stand-in.
    public protocol Sound: AnyObject {

        var volume: Float { get set }

        /// From −1, left, to 1, right.
        var pan: Float { get set }

        var rate: Float { get set }

        /// 0 plays once, negative until stopped.
        var numberOfLoops: Int { get set }

        /// Called when it plays to its end, loops included; not when it's
        /// stopped.
        var onFinish: (() -> Void)? { get set }

        /// Starts it, or resumes it after `pause()`.
        func play()

        func pause()

        /// Pauses and goes back to the start.
        func stop()
    }

    private struct Voice {

        let sound: any Sound

        /// The start it played for, as the node counts them.
        var startCount = 0

        var isStarted = false

        var isPaused = false
    }

    /// Whether each voice's latest start ran to its end, by node.
    private final class Endings {

        var finished: Set<ObjectIdentifier> = []
    }

    private let makeSound: (String) -> any Sound

    private var voices: [ObjectIdentifier: Voice] = [:]

    private let endings = Endings()

    /// Plays files from the app's bundle through `engine`.
    public convenience init(engine: AudioEngine = .shared) {
        let library = SoundLibrary(engine: engine)
        self.init { fileName in EngineSound(fileName, library: library) }
    }

    /// - Parameter makeSound: Makes what plays a node's file, the first
    ///   time the node plays.
    public init(makeSound: @escaping (String) -> any Sound) {
        self.makeSound = makeSound
    }

    /// The number of nodes it holds sounds for.
    public var playerCount: Int { voices.count }

    public func hasFinished(_ voice: AudioVoice) -> Bool {
        guard let playing = voices[voice.id], playing.isStarted, playing.startCount == voice.startCount else {
            return false
        }
        return endings.finished.contains(voice.id)
    }

    public func update(_ current: [AudioVoice]) {
        var present: Set<ObjectIdentifier> = []
        for audio in current {
            present.insert(audio.id)
        }
        for (id, voice) in voices where !present.contains(id) {
            // The node left the scene.
            voice.sound.stop()
            voice.sound.onFinish = nil
            voices[id] = nil
            endings.finished.remove(id)
        }
        for audio in current {
            guard var voice = voices[audio.id] ?? newVoice(for: audio) else { continue }
            let sound = voice.sound
            sound.volume = audio.gain
            sound.pan = audio.pan
            sound.rate = audio.playbackRate
            switch audio.state {
            case .playing:
                if !voice.isStarted || voice.startCount != audio.startCount {
                    if voice.isStarted { sound.stop() }
                    sound.numberOfLoops = audio.loops ? -1 : 0
                    endings.finished.remove(audio.id)
                    sound.play()
                    voice.isStarted = true
                    voice.isPaused = false
                    voice.startCount = audio.startCount
                } else if voice.isPaused {
                    sound.play()
                    voice.isPaused = false
                }
            case .paused:
                if voice.isStarted, !voice.isPaused {
                    sound.pause()
                    voice.isPaused = true
                }
            case .stopped:
                if voice.isStarted {
                    sound.stop()
                    voice.isStarted = false
                    voice.isPaused = false
                }
            }
            voices[audio.id] = voice
        }
    }

    /// A voice for a node that plays, and none for one that never has.
    private func newVoice(for audio: AudioVoice) -> Voice? {
        guard audio.state == .playing else { return nil }
        let sound = makeSound(audio.fileName)
        let endings = self.endings, id = audio.id
        sound.onFinish = { endings.finished.insert(id) }
        return Voice(sound: sound)
    }
}

/// The files a scene's sounds play, each loaded once through the engine
/// and kept. Embedded Swift has no weak references: a load holds the
/// library until it's answered.
final class SoundLibrary {

    private enum Entry {
        case loading([(any DynamicAudio.Sound) -> Void])
        case loaded(any DynamicAudio.Sound)
        case failed
    }

    let engine: AudioEngine

    private var entries: [String: Entry] = [:]

    init(engine: AudioEngine) {
        self.engine = engine
    }

    /// Calls `ready` with the file's sound once it has loaded, at once if it
    /// has; never if it can't load.
    func sound(_ fileName: String, _ ready: @escaping (any DynamicAudio.Sound) -> Void) {
        switch entries[fileName] {
        case .loaded(let sound):
            ready(sound)
        case .failed:
            break
        case .loading(var waiting):
            waiting.append(ready)
            entries[fileName] = .loading(waiting)
        case nil:
            entries[fileName] = .loading([ready])
            engine.load(.bundle / fileName) { result in
                guard case .loading(let waiting) = self.entries[fileName] else { return }
                switch result {
                case .success(let sound):
                    self.entries[fileName] = .loaded(sound)
                    for ready in waiting {
                        ready(sound)
                    }
                case .failure:
                    self.entries[fileName] = .failed
                }
            }
        }
    }
}

/// A node's sound through the engine: a voice for each start, played once
/// the file has loaded.
final class EngineSound: HostSceneAudio.Sound {

    let fileName: String

    private let library: SoundLibrary

    private var voice: (any Voice)?

    /// Counts starts, so a voice that ends after another started is
    /// ignored.
    private var start = 0

    /// Whether a start waits for the file.
    private var waiting = false

    private var paused = false

    var onFinish: (() -> Void)?

    var volume: Float = 1 {
        didSet { voice?.setVolume(volume) }
    }

    var pan: Float = 0 {
        didSet { voice?.setPan(pan) }
    }

    var rate: Float = 1 {
        didSet { voice?.setRate(rate) }
    }

    var numberOfLoops = 0

    init(_ fileName: String, library: SoundLibrary) {
        self.fileName = fileName
        self.library = library
    }

    func play() {
        if let voice, paused {
            paused = false
            voice.setPaused(false)
            return
        }
        guard voice == nil, !waiting else { return }
        paused = false
        waiting = true
        start += 1
        let start = self.start
        library.sound(fileName) { sound in
            guard self.waiting, self.start == start else { return }
            self.waiting = false
            self.begin(sound, start: start)
        }
    }

    private func begin(_ sound: any DynamicAudio.Sound, start: Int) {
        voice = library.engine.play(sound, volume: volume, pan: pan, rate: rate, loops: numberOfLoops) {
            guard self.start == start else { return }
            self.voice = nil
            self.onFinish?()
        }
    }

    func pause() {
        guard let voice, !paused else {
            // A start still waiting for its file doesn't play.
            waiting = false
            return
        }
        paused = true
        voice.setPaused(true)
    }

    func stop() {
        waiting = false
        paused = false
        // Its ending is no ending: the next start is a new one.
        start += 1
        let stopped = voice
        voice = nil
        stopped?.stop()
    }
}
