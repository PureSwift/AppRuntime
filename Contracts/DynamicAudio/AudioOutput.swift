import DynamicRuntime

/// The app's sound output: the host decodes and mixes, the guest says what
/// to play (`Documentation/Contracts/Audio.md`). App code uses
/// `AudioEngine`, which wraps this contract.
///
/// No sample crosses to the guest once a sound is loaded, and the host's
/// audio thread never enters the guest: starting, stopping, volume, pan
/// and rate are calls from the main thread, and the host mixes. Generated
/// audio goes through an `AudioStream`, a queue the guest fills ahead.
///
/// | Host | Implementation |
/// |---|---|
/// | iOS / macOS | `AVAudioEngine`: an `AVAudioPlayerNode` and an `AVAudioUnitVarispeed` per voice, an `AVAudioSourceNode` per stream |
/// | Linux | SDL3 audio, an `SDL_AudioStream` per voice and stream, decoded by GStreamer |
/// | Android | AAudio with the host's mixer |
/// | Browser | an `AudioContext`: an `AudioBufferSourceNode`, a `GainNode` and a `StereoPannerNode` per voice |
@DynamicRuntime("org.pureswift.audio.Output", requires: .audio)
public protocol AudioOutput: AnyObject {

    /// The output. The host keeps `delegate` while the output lives, and
    /// stops everything it plays when the guest releases it.
    static func make(_ delegate: AudioOutputDelegate) -> Self

    /// An `AudioOutputState` raw value.
    func state() -> Int32

    /// Starts a `suspended` output. Called from a user action: a browser
    /// makes no sound until one. Elsewhere it does nothing.
    func resume()

    /// The master volume, 0…1.
    func setVolume(_ volume: Float)

    /// Lets other apps' sound go on under this app's. Desktop hosts always
    /// mix.
    func setMixesWithOthers(_ mixes: Bool)

    // MARK: Sounds

    /// Loads the file `Files` names by `directory`, a `FileDirectory` raw
    /// value, and `path`, decoding off the main thread. `streaming` decodes
    /// as it plays, for music. Answered once, through `callback`.
    func load(_ directory: Int32, path: String, streaming: Bool, callback: SoundLoadCallback)

    /// Loads a whole file's bytes: a sound the app downloaded or made.
    func decode(_ data: [UInt8], streaming: Bool, callback: SoundLoadCallback)

    /// Plays a sound, and returns its voice, already playing; nil past the
    /// host's voice limit, or for a streaming sound that's already
    /// playing. `volume` 0…1, `pan` −1 left … 1 right, `rate` 0.5…2 (speed
    /// and pitch together), `loops` 0 once, n that many more times, −1
    /// until stopped.
    func play(_ sound: Sound, volume: Float, pan: Float, rate: Float, loops: Int32) -> Voice?

    // MARK: Generated audio

    /// A queue of 16-bit PCM the guest fills: 1 or 2 channels at a rate of
    /// 8000…48000, which the host resamples. Nil when the output is
    /// unavailable or the format isn't one of those.
    func makeStream(_ sampleRate: Int32, channels: Int32) -> AudioStream?
}

/// What the output tells the guest. Called on the main thread.
@DynamicCallback("org.pureswift.audio.OutputDelegate")
public protocol AudioOutputDelegate: AnyObject {

    /// An `AudioOutputState` raw value.
    func didChangeState(_ state: Int32)

    /// A voice ended, by itself or by `stop()`: its `identifier()`. The
    /// host lets it go then.
    func didFinish(_ voice: Int32)
}

/// The answer to one `load` or `decode`. Called once, on the main thread.
@DynamicCallback("org.pureswift.audio.LoadCallback")
public protocol SoundLoadCallback: AnyObject {

    func didLoad(_ sound: Sound)

    /// `code` is an `AudioError` raw value.
    func didFail(_ code: Int32)
}
