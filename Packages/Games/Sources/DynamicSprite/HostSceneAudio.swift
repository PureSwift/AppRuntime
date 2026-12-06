//
//  HostSceneAudio.swift
//  DynamicSprite
//

import DynamicMedia
import SpriteGraph

/// Plays a scene's audio nodes with the host's `AudioPlayer`, one player a
/// node: set it as the scene's `audioOutput`, and keep it.
///
/// ```swift
/// let audio = HostSceneAudio()
/// scene.audioOutput = audio
/// scene.addChild(AudioNode(fileNamed: "Sounds/theme.mp3"))
/// ```
///
/// - A node's file name is a path in the app's bundle (`.resource`).
/// - A node's player is made the first time it plays, and goes when the
///   node leaves the scene.
/// - Volume, after the scene's distance falloff, and playback rate follow
///   the node each frame. A node that doesn't loop plays once each time
///   it's started, and the scene hears when it ends.
/// - There's no stereo pan: `AudioPlayer` has none, so positional sound
///   only gets quieter with distance.
public final class HostSceneAudio: SceneAudioOutput {

    /// What a voice plays through: an `AudioPlayer`, or a stand-in.
    public protocol Sound: AnyObject {

        var volume: Float { get set }

        var rate: Float { get set }

        /// As `AudioPlayer`'s: 0 plays once, negative until stopped.
        var numberOfLoops: Int { get set }

        /// Called when it plays to its end, loops included.
        var onFinish: (() -> Void)? { get set }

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

    /// Plays files from the app's bundle.
    public convenience init() {
        self.init { fileName in PlayerSound(AudioPlayer(.resource(fileName))) }
    }

    /// - Parameter makeSound: Makes what plays a node's file, the first
    ///   time the node plays.
    public init(makeSound: @escaping (String) -> any Sound) {
        self.makeSound = makeSound
    }

    /// The number of players it holds.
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

/// An `AudioPlayer` as a voice's sound. Its delegate holds the callback
/// and not the player, so nothing holds the player in a cycle: it goes
/// with the voice, and stops then.
final class PlayerSound: HostSceneAudio.Sound {

    let player: AudioPlayer

    private let ending = Ending()

    var onFinish: (() -> Void)? {
        get { ending.onFinish }
        set { ending.onFinish = newValue }
    }

    init(_ player: AudioPlayer) {
        self.player = player
        player.delegate = ending
    }

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    var rate: Float {
        get { player.rate }
        set { player.rate = newValue }
    }

    var numberOfLoops: Int {
        get { player.numberOfLoops }
        set { player.numberOfLoops = newValue }
    }

    func play() {
        player.play()
    }

    func pause() {
        player.pause()
    }

    func stop() {
        player.stop()
    }

    private final class Ending: AudioPlayerDelegate {

        var onFinish: (() -> Void)?

        func audioPlayerDidFinishPlaying(_ player: AudioPlayer, successfully flag: Bool) {
            onFinish?()
        }
    }
}
