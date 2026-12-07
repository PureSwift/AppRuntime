import Dispatch
import DynamicAudio
import DynamicFiles
import DynamicRuntime
import RuntimeABI
import RuntimeCore
import RuntimeHost

/// The `AudioOutput` contract over a host's `AudioPlatform`: what every
/// host written in Swift shares.
///
/// It finds each file before the platform sees it, decodes off the main
/// thread and answers on it, keeps every voice until it ends whether or
/// not the guest still holds it, plays a streaming sound once at a time,
/// keeps to the voice limit, and asks for a stream's frames once each time
/// its queue runs low.
///
/// ```swift
/// HostAudioOutput.platform = MyAudio()
/// HostAudioModule.register(in: runtime)
/// ```
///
/// Main thread only, but for the platform's decoding.
public final class HostAudioOutput: AudioOutput {

    // MARK: The host's settings

    /// The platform's mixer and decoders. Without one, the output is
    /// `unavailable`.
    nonisolated(unsafe) public static var platform: (any AudioPlatform)?

    /// The most voices playing at once, across outputs; `play` returns nil
    /// past it. The contract promises at least 32.
    nonisolated(unsafe) public static var maximumVoices = 32

    /// Where a file `Files` names is, as the platform takes it. It fails
    /// as `Files` would, and with `notFound` for a directory. The default
    /// is `HostFiles`' path.
    nonisolated(unsafe) public static var findFile: (Int32, String) throws(FileError) -> String = findPath

    /// Runs a decode. A global queue by default.
    nonisolated(unsafe) public static var work: (@escaping @Sendable () -> Void) -> Void = { job in
        DispatchQueue.global(qos: .userInitiated).async(execute: job)
    }

    /// Brings an answer back to the main thread. The main queue by default.
    nonisolated(unsafe) public static var deliver: (@escaping @Sendable () -> Void) -> Void = { job in
        DispatchQueue.main.async(execute: job)
    }

    /// `HostFiles`' path of a file, checked to be one.
    public static func findPath(_ directory: Int32, _ path: String) throws(FileError) -> String {
        let found = try HostFiles.path(of: directory, path: path)
        guard HostFiles.kind(ofItemAt: found) == .file else {
            throw .notFound
        }
        return found
    }

    /// Forgets the platform and the settings, for tests and for a host
    /// that starts the guest again.
    public static func reset() {
        platform = nil
        maximumVoices = 32
        findFile = findPath
        work = { DispatchQueue.global(qos: .userInitiated).async(execute: $0) }
        deliver = { DispatchQueue.main.async(execute: $0) }
        waiting = [:]
        sounds = [:]
        playingCount = 0
    }

    /// Loads the platform hasn't answered.
    public static var pendingCount: Int {
        waiting.count
    }

    /// Voices playing, across outputs.
    public static var voiceCount: Int {
        playingCount
    }

    nonisolated(unsafe) private static var waiting: [Int: any SoundLoadCallback] = [:]

    nonisolated(unsafe) private static var nextLoad = 0

    nonisolated(unsafe) static var sounds: [Int32: WeakSound] = [:]

    nonisolated(unsafe) static var nextSound: Int32 = 1

    nonisolated(unsafe) static var nextVoice: Int32 = 1

    nonisolated(unsafe) private static var playingCount = 0

    struct WeakSound {
        weak var sound: HostSound?
    }

    // MARK: An output

    private let delegate: any AudioOutputDelegate

    /// The platform's mixer; nil when it has none.
    public private(set) var platformOutput: (any PlatformAudioOutput)?

    private var lastState: AudioOutputState

    /// Every voice playing, held until it ends.
    private var voices: [Int32: HostVoice] = [:]

    init(delegate: any AudioOutputDelegate) {
        self.delegate = delegate
        lastState = .unavailable
        platformOutput = Self.platform?.makeOutput(for: self)
        lastState = platformOutput?.state ?? .unavailable
    }

    deinit {
        // The guest let it go: everything it plays stops, without a word.
        Self.playingCount -= voices.count
        voices = [:]
        platformOutput?.close()
    }

    public static func make(_ delegate: any AudioOutputDelegate) -> HostAudioOutput {
        HostAudioOutput(delegate: delegate)
    }

    public func state() -> Int32 {
        lastState.rawValue
    }

    public func resume() {
        platformOutput?.resume()
    }

    public func setVolume(_ volume: Float) {
        platformOutput?.setVolume(Self.clamp(volume, 0, 1, otherwise: 1))
    }

    public func setMixesWithOthers(_ mixes: Bool) {
        platformOutput?.setMixesWithOthers(mixes)
    }

    // MARK: Sounds

    public func load(_ directory: Int32, path: String, streaming: Bool, callback: any SoundLoadCallback) {
        let found: String
        do throws(FileError) {
            found = try Self.findFile(directory, path)
        } catch {
            callback.didFail(AudioError.notFound.rawValue)
            return
        }
        start(.file(path: found), streaming: streaming, callback: callback)
    }

    public func decode(_ data: [UInt8], streaming: Bool, callback: any SoundLoadCallback) {
        guard !data.isEmpty else {
            callback.didFail(AudioError.unsupportedFormat.rawValue)
            return
        }
        start(.data(data), streaming: streaming, callback: callback)
    }

    private func start(_ source: HostAudioSource, streaming: Bool, callback: any SoundLoadCallback) {
        guard platformOutput != nil, let platform = Self.platform else {
            callback.didFail(AudioError.unavailable.rawValue)
            return
        }
        // The callback is the guest's: it stays here, on the main thread,
        // and only its number goes to the decode.
        let number = Self.nextLoad
        Self.nextLoad &+= 1
        Self.waiting[number] = callback
        let decoder = UncheckedBox(platform)
        Self.work {
            decoder.value.decode(source, streaming: streaming) { result in
                let result = UncheckedBox(result)
                Self.deliver {
                    guard let callback = Self.waiting.removeValue(forKey: number) else { return }
                    switch result.value {
                    case .success(let sound):
                        callback.didLoad(HostSound(sound, streaming: streaming))
                    case .failure(let error):
                        callback.didFail(error.rawValue)
                    }
                }
            }
        }
    }

    // MARK: Playing

    public func play(_ sound: any Sound, volume: Float, pan: Float, rate: Float, loops: Int32) -> (any Voice)? {
        guard let platformOutput,
              let sound = Self.sounds[sound.identifier()]?.sound,
              Self.playingCount < Self.maximumVoices,
              !(sound.streams && sound.voice != nil) else {
            return nil
        }
        let number = Self.nextVoice
        Self.nextVoice &+= 1
        if Self.nextVoice <= 0 {
            Self.nextVoice = 1
        }
        let output = Unmanaged.passUnretained(self)
        let made = platformOutput.play(sound.sound,
                                       volume: Self.clamp(volume, 0, 1, otherwise: 1),
                                       pan: Self.clamp(pan, -1, 1, otherwise: 0),
                                       rate: Self.clamp(rate, 0.5, 2, otherwise: 1),
                                       loops: max(loops, -1)) { [weak sound] in
            // The output is alive: it closes its platform output, which
            // calls nothing after, when it goes.
            output.takeUnretainedValue().finished(number, sound: sound)
        }
        guard let made else { return nil }
        let voice = HostVoice(made, number: number)
        voices[number] = voice
        Self.playingCount += 1
        if sound.streams {
            sound.voice = number
        }
        return voice
    }

    private func finished(_ number: Int32, sound: HostSound?) {
        guard let voice = voices.removeValue(forKey: number) else { return }
        voice.isFinished = true
        Self.playingCount -= 1
        if sound?.voice == number {
            sound?.voice = nil
        }
        delegate.didFinish(number)
    }

    // MARK: Generated audio

    public func makeStream(_ sampleRate: Int32, channels: Int32) -> (any AudioStream)? {
        guard let platformOutput, (8000...48000).contains(sampleRate), (1...2).contains(channels) else {
            return nil
        }
        let stream = HostAudioStream(channels: Int(channels))
        let weak = WeakStream(stream: stream)
        guard let made = platformOutput.makeStream(sampleRate: Int(sampleRate), channels: Int(channels), low: {
            weak.stream?.low()
        }) else {
            return nil
        }
        stream.platformStream = made
        return stream
    }

    private struct WeakStream {
        weak var stream: HostAudioStream?
    }

    // MARK: From the platform

    /// The platform's output changed state.
    public func stateChanged(_ state: AudioOutputState) {
        guard state != lastState else { return }
        lastState = state
        delegate.didChangeState(state.rawValue)
    }

    /// The voices playing on this output.
    public var playingVoices: Int {
        voices.count
    }

    static func clamp(_ value: Float, _ low: Float, _ high: Float, otherwise: Float) -> Float {
        value.isNaN ? otherwise : min(max(value, low), high)
    }
}

/// A decoded sound, as the guest holds it.
public final class HostSound: Sound {

    public let sound: any PlatformSound

    /// Whether it decodes as it plays.
    public let streams: Bool

    let number: Int32

    /// The voice playing a streaming sound.
    var voice: Int32?

    init(_ sound: any PlatformSound, streaming: Bool) {
        self.sound = sound
        self.streams = streaming
        number = HostAudioOutput.nextSound
        HostAudioOutput.nextSound &+= 1
        if HostAudioOutput.nextSound <= 0 {
            HostAudioOutput.nextSound = 1
        }
        HostAudioOutput.sounds[number] = HostAudioOutput.WeakSound(sound: self)
    }

    deinit {
        HostAudioOutput.sounds[number] = nil
    }

    public func identifier() -> Int32 {
        number
    }

    public func duration() -> Double {
        sound.duration
    }

    public func channels() -> Int32 {
        Int32(sound.channels)
    }

    public func isStreaming() -> Bool {
        streams
    }
}

/// A voice, as the guest holds it. Once it has finished, it does nothing.
public final class HostVoice: Voice {

    public let voice: any PlatformVoice

    let number: Int32

    var isFinished = false

    init(_ voice: any PlatformVoice, number: Int32) {
        self.voice = voice
        self.number = number
    }

    public func identifier() -> Int32 {
        number
    }

    public func isPlaying() -> Bool {
        !isFinished && voice.isPlaying
    }

    public func setPaused(_ paused: Bool) {
        guard !isFinished else { return }
        voice.setPaused(paused)
    }

    public func setVolume(_ volume: Float) {
        guard !isFinished else { return }
        voice.setVolume(HostAudioOutput.clamp(volume, 0, 1, otherwise: 1))
    }

    public func setPan(_ pan: Float) {
        guard !isFinished else { return }
        voice.setPan(HostAudioOutput.clamp(pan, -1, 1, otherwise: 0))
    }

    public func setRate(_ rate: Float) {
        guard !isFinished else { return }
        voice.setRate(HostAudioOutput.clamp(rate, 0.5, 2, otherwise: 1))
    }

    public func stop() {
        guard !isFinished else { return }
        voice.stop()
    }
}

/// A stream, as the guest holds it.
public final class HostAudioStream: AudioStream {

    public internal(set) var platformStream: (any PlatformStream)?

    let channels: Int

    private var delegate: (any AudioStreamDelegate)?

    /// Whether the guest was asked for frames and hasn't written since.
    private var asked = false

    init(channels: Int) {
        self.channels = channels
    }

    deinit {
        platformStream?.close()
    }

    public func setDelegate(_ delegate: (any AudioStreamDelegate)?) {
        self.delegate = delegate
    }

    public func write(_ samples: [UInt8]) -> Int32 {
        guard let platformStream else { return 0 }
        asked = false
        let frameSize = channels * 2
        let whole = samples.count / frameSize * frameSize
        guard whole > 0 else { return 0 }
        let bytes = whole == samples.count ? samples : Array(samples[0..<whole])
        return Int32(clamping: platformStream.write(bytes))
    }

    public func queuedFrames() -> Int32 {
        Int32(clamping: platformStream?.queuedFrames ?? 0)
    }

    public func capacity() -> Int32 {
        Int32(clamping: platformStream?.capacity ?? 0)
    }

    public func setPaused(_ paused: Bool) {
        platformStream?.setPaused(paused)
    }

    public func setVolume(_ volume: Float) {
        platformStream?.setVolume(HostAudioOutput.clamp(volume, 0, 1, otherwise: 1))
    }

    public func clear() {
        platformStream?.clear()
    }

    /// The platform's queue fell below half: the guest is asked once for
    /// what would fill it, until it next writes.
    func low() {
        guard let platformStream, let delegate, !asked else { return }
        let queued = platformStream.queuedFrames
        let capacity = platformStream.capacity
        guard queued < capacity / 2 else { return }
        asked = true
        delegate.needsFrames(Int32(clamping: capacity - queued))
    }
}

/// Carries a value the main thread owns across a hop to another thread
/// and back.
struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
