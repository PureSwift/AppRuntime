import DynamicRuntime

/// Audio the guest computes: signed 16-bit little-endian PCM, interleaved,
/// written ahead into a queue the host's audio thread drains. Its latency
/// is the queue's depth, so it's for generated sound; effects and music
/// are `Sound`s. App code uses `PCMStream`, which wraps it.
///
/// A new stream is silent until the first `write`. When the queue runs
/// dry the host plays silence and carries on.
@DynamicRuntime("org.pureswift.audio.Stream")
public protocol AudioStream: AnyObject {

    /// Hears when the queue runs low. The host keeps it until it's set to
    /// nil or the stream is released.
    func setDelegate(_ delegate: AudioStreamDelegate?)

    /// Copies as many whole frames as fit, and returns how many. Never
    /// blocks. A frame is one sample per channel.
    func write(_ samples: [UInt8]) -> Int32

    /// Frames waiting to be played.
    func queuedFrames() -> Int32

    /// Frames the queue holds.
    func capacity() -> Int32

    func setPaused(_ paused: Bool)

    /// 0…1.
    func setVolume(_ volume: Float)

    /// Drops what's queued, for a seek or a reset.
    func clear()
}

/// Called on the main thread.
@DynamicCallback("org.pureswift.audio.StreamDelegate")
public protocol AudioStreamDelegate: AnyObject {

    /// The queue fell below half its capacity: `frames` would fill it.
    func needsFrames(_ frames: Int32)
}
