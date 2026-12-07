import DynamicFiles
import DynamicRuntime

/// Plays sounds through the host's mixer: effects and music, placed and
/// pitched, with as many at once as the host mixes.
///
/// ```swift
/// let audio = AudioEngine.shared
/// let jump = try await audio.load(.bundle / "Sounds/jump.wav")
/// audio.play(jump, pan: -0.5)
///
/// let music = try await audio.load(.bundle / "Music/level1.mp3", streaming: true)
/// let theme = audio.play(music, volume: 0.6, loops: -1)
/// ```
///
/// - Loading happens off the main thread, in the host; `streaming` decodes
///   as it plays, for music.
/// - `play` is heard within the device's buffer. Its voice plays to its end
///   whether or not it's kept; keep it to change it or stop it.
/// - Arguments are clamped: `volume` to 0…1, `pan` to −1…1, `rate` to
///   0.5…2, `loops` to −1 or more.
/// - On a host without the `Audio` contract, or without `.audio` in the
///   manifest, `state` is `unavailable`: loads fail with `.unavailable`
///   and `play` returns nil.
///
/// Generated audio goes through `makeStream`. Main thread only.
public final class AudioEngine {

    /// One for the app.
    nonisolated(unsafe) public static let shared = AudioEngine()

    /// The host's output; nil on a host without it.
    public let output: (any AudioOutput)?

    public private(set) var state: AudioOutputState

    /// Called when `state` changes.
    public var onStateChange: ((AudioOutputState) -> Void)?

    /// The output's delegate, which the host keeps.
    private let events: OutputEvents?

    /// What to call when a voice finishes, by its identifier.
    private var finishing: [Int32: () -> Void] = [:]

    #if !EMBEDDED_NO_CONCURRENCY
    private let subscribers = EventSubscribers<AudioOutputState, Never>()
    #endif

    public init() {
        guard AudioOutputProxy.isAvailable else {
            output = nil
            events = nil
            state = .unavailable
            return
        }
        // The host keeps the delegate; it reaches this engine unretained,
        // since the engine keeps the output.
        let events = OutputEvents()
        let output = AudioOutputProxy.make(events)
        self.output = output
        self.events = events
        state = AudioOutputState(rawValue: output.state()) ?? .unavailable
        events.engine = Unmanaged.passUnretained(self)
    }

    deinit {
        events?.engine = nil
        #if !EMBEDDED_NO_CONCURRENCY
        subscribers.finishAll()
        #endif
    }

    // MARK: The output

    /// Starts a `suspended` output: call it from a tap, a key or a button.
    public func resume() {
        output?.resume()
    }

    /// The master volume, 0…1.
    public var volume: Float = 1 {
        didSet {
            volume = AudioEngine.clamp(volume, 0, 1, otherwise: 1)
            output?.setVolume(volume)
        }
    }

    /// Lets other apps' sound go on under this app's, as a game's should.
    /// Off by default.
    public var mixesWithOthers = false {
        didSet {
            output?.setMixesWithOthers(mixesWithOthers)
        }
    }

    #if !EMBEDDED_NO_CONCURRENCY
    /// `state`, each time it changes, from when the stream is first
    /// awaited. It ends when the engine is released.
    public var states: EventStream<AudioOutputState, Never> {
        let (stream, continuation) = EventStream<AudioOutputState, Never>.makeStream()
        let subscribers = self.subscribers
        let id = subscribers.add(continuation)
        continuation.onTermination = {
            subscribers.remove(id)
        }
        return stream
    }
    #endif

    // MARK: Sounds

    /// Loads a file: in the bundle, usually, or one the app wrote.
    public func load(_ file: FilePath, streaming: Bool = false, completion: @escaping (Result<any Sound, AudioError>) -> Void) {
        start(SoundLoad(completion: completion)) { output, load in
            guard file.isValid, !file.path.isEmpty else {
                load.didFail(AudioError.invalidArgument.rawValue)
                return
            }
            output.load(file.directory.rawValue, path: file.path, streaming: streaming, callback: load)
        }
    }

    /// Loads a whole file's bytes.
    public func decode(_ data: [UInt8], streaming: Bool = false, completion: @escaping (Result<any Sound, AudioError>) -> Void) {
        start(SoundLoad(completion: completion)) { output, load in
            output.decode(data, streaming: streaming, callback: load)
        }
    }

    private func start(_ load: SoundLoad, _ call: (any AudioOutput, SoundLoad) -> Void) {
        guard let output else {
            load.didFail(AudioError.unavailable.rawValue)
            return
        }
        call(output, load)
    }

    #if !EMBEDDED_NO_CONCURRENCY
    /// Loads a file: in the bundle, usually, or one the app wrote.
    ///
    /// - Throws: `AudioError`: `notFound`, `unsupportedFormat`,
    ///   `unavailable`, `invalidArgument` for a path no host takes, and
    ///   `cancelled`.
    public nonisolated(nonsending) func load(_ file: FilePath, streaming: Bool = false) async throws(AudioError) -> any Sound {
        try await waitForLoad { completion in
            self.load(file, streaming: streaming, completion: completion)
        }
    }

    /// Loads a whole file's bytes.
    public nonisolated(nonsending) func decode(_ data: [UInt8], streaming: Bool = false) async throws(AudioError) -> any Sound {
        try await waitForLoad { completion in
            self.decode(data, streaming: streaming, completion: completion)
        }
    }

    private nonisolated(nonsending) func waitForLoad(_ start: (@escaping (Result<any Sound, AudioError>) -> Void) -> Void) async throws(AudioError) -> any Sound {
        // A cancelled load's sound, when it comes, is let go.
        try await withCallback { (callback: Callback<any Sound, AudioError>) in
            start { callback.resume(with: $0) }
        } onCancel: { callback in
            callback.resume(throwing: .cancelled)
        }
    }
    #endif

    // MARK: Playing

    /// Plays a sound, and returns its voice; nil when the output is
    /// unavailable, past the host's voice limit, or for a streaming sound
    /// that's already playing. `onFinish` is called when it ends, by itself
    /// or by `stop()`.
    @discardableResult
    public func play(_ sound: any Sound, volume: Float = 1, pan: Float = 0, rate: Float = 1, loops: Int = 0,
                     onFinish: (() -> Void)? = nil) -> (any Voice)? {
        guard let output else { return nil }
        let voice = output.play(sound,
                                volume: AudioEngine.clamp(volume, 0, 1, otherwise: 1),
                                pan: AudioEngine.clamp(pan, -1, 1, otherwise: 0),
                                rate: AudioEngine.clamp(rate, 0.5, 2, otherwise: 1),
                                loops: Int32(clamping: max(loops, -1)))
        if let voice, let onFinish {
            finishing[voice.identifier()] = onFinish
        }
        return voice
    }

    #if !EMBEDDED_NO_CONCURRENCY
    /// Plays a sound and returns when it ends, or at once with `false` when
    /// it couldn't play. Cancelling the task stops it.
    @discardableResult
    public nonisolated(nonsending) func playToEnd(_ sound: any Sound, volume: Float = 1, pan: Float = 0, rate: Float = 1, loops: Int = 0) async -> Bool {
        var playing: (any Voice)?
        return await withCallback { (callback: Callback<Bool, Never>) in
            playing = self.play(sound, volume: volume, pan: pan, rate: rate, loops: loops) {
                callback.resume(returning: true)
            }
            if playing == nil {
                callback.resume(returning: false)
            }
        } onCancel: { callback in
            playing?.stop()
            callback.resume(returning: true)
        }
    }
    #endif

    // MARK: Generated audio

    /// A queue of 16-bit PCM to fill: `sampleRate` 8000…48000, `channels`
    /// 1 or 2.
    ///
    /// - Throws: `invalidArgument` for another format, `unavailable` when
    ///   the output is.
    public func makeStream(sampleRate: Int, channels: Int) throws(AudioError) -> PCMStream {
        guard (8000...48000).contains(sampleRate), (1...2).contains(channels) else {
            throw .invalidArgument
        }
        guard let output, let stream = output.makeStream(Int32(sampleRate), channels: Int32(channels)) else {
            throw .unavailable
        }
        return PCMStream(stream, sampleRate: sampleRate, channels: channels)
    }

    // MARK: From the host

    fileprivate func stateChanged(_ raw: Int32) {
        let state = AudioOutputState(rawValue: raw) ?? .unavailable
        guard state != self.state else { return }
        self.state = state
        onStateChange?(state)
        #if !EMBEDDED_NO_CONCURRENCY
        subscribers.yield(state)
        #endif
    }

    fileprivate func finished(_ voice: Int32) {
        finishing.removeValue(forKey: voice)?()
    }

    /// A value in `low…high`; `otherwise` for NaN.
    static func clamp(_ value: Float, _ low: Float, _ high: Float, otherwise: Float) -> Float {
        value.isNaN ? otherwise : min(max(value, low), high)
    }
}

/// The output's delegate, which the host keeps.
private final class OutputEvents: AudioOutputDelegate {

    var engine: Unmanaged<AudioEngine>?

    func didChangeState(_ state: Int32) {
        engine?.takeUnretainedValue().stateChanged(state)
    }

    func didFinish(_ voice: Int32) {
        engine?.takeUnretainedValue().finished(voice)
    }
}

/// One load, answered once.
final class SoundLoad: SoundLoadCallback {

    private var completion: ((Result<any Sound, AudioError>) -> Void)?

    init(completion: @escaping (Result<any Sound, AudioError>) -> Void) {
        self.completion = completion
    }

    private func finish(_ result: Result<any Sound, AudioError>) {
        let completion = self.completion
        self.completion = nil
        completion?(result)
    }

    func didLoad(_ sound: any Sound) {
        finish(.success(sound))
    }

    func didFail(_ code: Int32) {
        finish(.failure(AudioError(rawValue: code) ?? .unsupportedFormat))
    }
}
