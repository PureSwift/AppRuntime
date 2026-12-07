import DynamicRuntime

/// Audio the app computes, queued ahead for the host to play: from
/// `AudioEngine.makeStream(sampleRate:channels:)`.
///
/// ```swift
/// let stream = try AudioEngine.shared.makeStream(sampleRate: 22050, channels: 1)
/// stream.onNeedsFrames = { frames in
///     stream.write(synth.render(frames))
/// }
/// ```
///
/// Fill it when `onNeedsFrames` asks, which the host does when the queue
/// falls below half, or from a frame callback. Its latency is the queue's
/// depth. Main thread only.
public final class PCMStream {

    /// The host's queue, for what this doesn't wrap.
    public let stream: any AudioStream

    public let sampleRate: Int

    public let channels: Int

    /// Called when the queue falls below half: the frames that would fill
    /// it.
    public var onNeedsFrames: ((Int) -> Void)?

    private let events: StreamEvents

    /// What `write(_:) async` still has to write, and its continuation.
    private var pending: (buffer: PCMBuffer, written: Int, done: () -> Void)?

    init(_ stream: any AudioStream, sampleRate: Int, channels: Int) {
        self.stream = stream
        self.sampleRate = sampleRate
        self.channels = channels
        // The host keeps the delegate; it reaches this stream unretained.
        events = StreamEvents()
        events.stream = Unmanaged.passUnretained(self)
        stream.setDelegate(events)
    }

    deinit {
        events.stream = nil
        stream.setDelegate(nil)
    }

    /// Frames waiting to be played.
    public var queuedFrames: Int {
        Int(stream.queuedFrames())
    }

    /// Frames the queue holds.
    public var capacity: Int {
        Int(stream.capacity())
    }

    /// Queues as many whole frames as fit, and returns how many. A buffer
    /// with another channel count is refused.
    @discardableResult
    public func write(_ buffer: PCMBuffer) -> Int {
        queue(buffer)
    }

    private func queue(_ buffer: PCMBuffer) -> Int {
        guard buffer.channels == channels, buffer.frames > 0 else { return 0 }
        return Int(stream.write(buffer.bytes))
    }

    public var isPaused = false {
        didSet {
            stream.setPaused(isPaused)
        }
    }

    /// 0…1.
    public var volume: Float = 1 {
        didSet {
            volume = AudioEngine.clamp(volume, 0, 1, otherwise: 1)
            stream.setVolume(volume)
        }
    }

    /// Drops what's queued, and anything `write(_:) async` was waiting to
    /// write, which then returns.
    public func clear() {
        stream.clear()
        finishPending()
    }

    #if !EMBEDDED_NO_CONCURRENCY
    /// Queues all of `buffer`, waiting while the queue is full. One at a
    /// time: a second call while one waits finishes the first. Cancelling
    /// the task drops what wasn't written.
    public nonisolated(nonsending) func write(_ buffer: PCMBuffer) async {
        guard buffer.channels == channels else { return }
        finishPending()
        let written = queue(buffer)
        guard written < buffer.frames else { return }
        await withCallback { (callback: Callback<Void, Never>) in
            self.pending = (buffer, written, { callback.resume(returning: ()) })
        } onCancel: { callback in
            self.pending = nil
            callback.resume(returning: ())
        }
    }
    #endif

    private func finishPending() {
        let done = pending?.done
        pending = nil
        done?()
    }

    fileprivate func needsFrames(_ frames: Int) {
        if var waiting = pending {
            let written = Int(stream.write(waiting.buffer.bytes(from: waiting.written)))
            waiting.written += written
            if waiting.written >= waiting.buffer.frames {
                pending = nil
                waiting.done()
            } else {
                pending = waiting
            }
            return
        }
        onNeedsFrames?(frames)
    }
}

/// The stream's delegate, which the host keeps.
private final class StreamEvents: AudioStreamDelegate {

    var stream: Unmanaged<PCMStream>?

    func needsFrames(_ frames: Int32) {
        stream?.takeUnretainedValue().needsFrames(Int(frames))
    }
}
