import DynamicAudio

/// What a sound is loaded from, checked and found.
public enum HostAudioSource: Equatable, Sendable {

    /// An absolute path, of a file that's there; or what
    /// `HostAudioOutput.findFile` gave, for a host whose files aren't all
    /// paths.
    case file(path: String)

    /// A whole file's bytes.
    case data([UInt8])
}

/// The platform's sound: its mixer and its decoders. The host gives one to
/// `HostAudioOutput.platform` before the app starts.
///
/// | Host | Platform |
/// |---|---|
/// | iOS / macOS | DarwinAppRuntime's `DarwinAudio`: `AVAudioEngine`, `AVAudioFile` |
/// | Linux | LinuxAppRuntime's `LinuxAudio`: SDL3 audio, GStreamer |
public protocol AudioPlatform: AnyObject {

    /// The platform's output for one of the guest's; nil when there's no
    /// device, and the guest's output is then `unavailable`. Main thread.
    func makeOutput(for output: HostAudioOutput) -> (any PlatformAudioOutput)?

    /// Decodes a sound, resampled to the device's rate. `streaming` keeps
    /// only what it needs to decode as it plays. Called off the main
    /// thread, and may answer on any thread, once; `HostAudioOutput`
    /// brings the answer back.
    func decode(_ source: HostAudioSource, streaming: Bool, completion: @escaping (Result<any PlatformSound, AudioError>) -> Void)
}

/// The platform's mixer for one output. Main thread only.
///
/// It reports what happens to the `HostAudioOutput` it was made for, on
/// the main thread: `stateChanged`. While it isn't `running`, its voices
/// and streams keep their place and don't play on in silence.
public protocol PlatformAudioOutput: AnyObject {

    var state: AudioOutputState { get }

    func resume()

    func setVolume(_ volume: Float)

    func setMixesWithOthers(_ mixes: Bool)

    /// Plays a sound now; nil when the platform can't take another voice.
    /// The arguments are in range: `volume` 0…1, `pan` −1…1, `rate`
    /// 0.5…2, `loops` −1 or more. `finished` is called once, on the main
    /// thread, when it ends by itself or by `stop()`, and not after
    /// `close()`.
    func play(_ sound: any PlatformSound, volume: Float, pan: Float, rate: Float, loops: Int32,
              finished: @escaping () -> Void) -> (any PlatformVoice)?

    /// A queue of signed 16-bit little-endian interleaved PCM, at
    /// `sampleRate` (8000…48000) with `channels` (1 or 2), which the
    /// platform resamples. `low` is called on the main thread when the
    /// queue falls below half its capacity. Nil when it can't make one.
    func makeStream(sampleRate: Int, channels: Int, low: @escaping () -> Void) -> (any PlatformStream)?

    /// The guest let the output go: stop every voice and stream.
    func close()
}

/// A decoded sound. Its voices keep it while they play.
public protocol PlatformSound: AnyObject {

    /// Seconds.
    var duration: Double { get }

    var channels: Int { get }
}

/// A sound playing. Main thread only.
public protocol PlatformVoice: AnyObject {

    var isPlaying: Bool { get }

    func setPaused(_ paused: Bool)

    func setVolume(_ volume: Float)

    func setPan(_ pan: Float)

    func setRate(_ rate: Float)

    func stop()
}

/// A queue of PCM the platform's audio thread drains. Main thread only.
public protocol PlatformStream: AnyObject {

    /// Queues whole frames from `samples`, as many as fit, and returns how
    /// many.
    func write(_ samples: [UInt8]) -> Int

    var queuedFrames: Int { get }

    var capacity: Int { get }

    func setPaused(_ paused: Bool)

    func setVolume(_ volume: Float)

    func clear()

    /// The stream was let go.
    func close()
}
